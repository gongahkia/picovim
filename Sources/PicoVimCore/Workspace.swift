/// Every command refers to Neovim handles, never an index from a stale view.
package enum WorkspaceAction: Sendable {
    case create
    case select(TabpageID)
    case close(TabpageID)
    case move(TabpageID, left: Bool)
    /// Put the workspace at this zero-based position, and select it.
    case reorder(TabpageID, to: Int)
    /// Put the file at this zero-based position in every file strip.
    case reorderFile(BufferID, to: Int)
    /// Open dropped files (absolute paths) in a split, or beside it.
    case drop([String], in: WindowID?, split: Bool)
    /// Show a listed file in a new workspace after the current one.
    case newWorkspace(BufferID)
    case show(BufferID, in: WindowID)
    case closeFile(BufferID, in: WindowID)

    fileprivate var arguments: [Value] {
        switch self {
        case .create: [.string("create")]
        case .select(let tab): [.string("select"), .int(tab.rawValue)]
        case .close(let tab): [.string("close"), .int(tab.rawValue)]
        case .move(let tab, let left): [.string("move"), .int(tab.rawValue), .bool(left)]
        case .reorder(let tab, let position): [.string("reorder"), .int(tab.rawValue), .int(position)]
        case .reorderFile(let buffer, let position): [.string("reorder_file"), .int(buffer.rawValue), .int(position)]
        case .newWorkspace(let buffer): [.string("tab_buffer"), .int(buffer.rawValue)]
        case .drop(let paths, let window, let split):
            [.string("drop"), .int(window?.rawValue ?? 0), .bool(split), .array(paths.map(Value.string))]
        case .show(let buffer, let window): [.string("show"), .int(buffer.rawValue), .int(window.rawValue)]
        case .closeFile(let buffer, let window): [.string("delete"), .int(buffer.rawValue), .int(window.rawValue)]
        }
    }
}

/// A skipped metadata notification must still invalidate the previous files
/// even if the newest notification only changed the layout.
package struct WorkspaceRevision: Equatable, Sendable {
    private(set) var sequence: UInt64 = 0
    package private(set) var buffers: UInt64 = 0

    mutating func advance(buffersChanged: Bool) {
        sequence &+= 1
        if buffersChanged { buffers = sequence }
    }
}

extension NeovimSession {
    /// One invalidation reader per attached UI. A newer revision supersedes
    /// both a waiting invalidation and a query already in flight.
    package var workspaceChanges: AsyncStream<WorkspaceRevision> { rpc.workspaceChanges }

    package func watchWorkspace() async throws {
        try await rpc.call("nvim_exec_lua", [.string(Self.observeWorkspace), .array([.int(capabilities.channel)])])
    }

    package func setNativeTabline(_ enabled: Bool) async throws {
        try await rpc.call("nvim_ui_set_option", [.string("ext_tabline"), .bool(enabled)])
    }

    package func workspaceIsCurrent(_ revision: WorkspaceRevision) async -> Bool {
        await rpc.workspaceIsCurrent(revision)
    }

    package func perform(_ action: WorkspaceAction) async throws {
        // A rejected operation may still have run autocommands or changed focus.
        var refreshBuffers = true
        defer { rpc.invalidateWorkspace(buffersChanged: refreshBuffers) }
        try await rpc.call("nvim_exec_lua", [.string(Self.workspaceCommand), .array(action.arguments)])
        if case .select = action { refreshBuffers = false }
    }

    private static let observeWorkspace = #"""
        local channel = ...
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimWorkspace' .. channel, { clear = true })
        local pending, dirty = false, true
        local function changed(buffers)
          if buffers then dirty = true end
          if pending then return end
          pending = true
          vim.schedule(function()
            local refresh = dirty
            pending, dirty = false, false
            if vim.v.exiting == vim.NIL then vim.rpcnotify(channel, 'picovim_workspace_changed', refresh) end
          end)
        end
        local layout = {'VimResized','WinResized','WinEnter','TabEnter','BufEnter'}
        local metadata = {
          'VimEnter','WinNew','WinClosed','TabNew','TabClosed','BufNew','BufAdd','BufDelete',
          'BufWipeout','BufFilePost','BufWinEnter','BufReadPost','BufUnload','TermOpen','TermClose',
        }
        -- 0.13 replaces BufModifiedSet with OptionSet modified.
        if vim.fn.exists('##BufModifiedSet') == 1 then table.insert(metadata, 'BufModifiedSet') end
        if vim.fn.exists('##TabMoved') == 1 then
          table.insert(layout, 'TabMoved')
        else
          api.nvim_create_autocmd('CmdlineLeave', { group = group, pattern = ':', callback = function()
            if vim.fn.getcmdline():match('%f[%a]tabm') then changed() end
          end })
        end
        api.nvim_create_autocmd(layout, {group = group, callback = function() changed(false) end})
        api.nvim_create_autocmd(metadata, {group = group, callback = function() changed(true) end})
        local popup = false
        api.nvim_create_autocmd({'CompleteChanged','CompleteDone'}, { group = group, callback = function(ev)
          local visible = ev.event == 'CompleteChanged' and vim.fn.pumvisible() == 1
          if popup ~= visible then popup = visible; changed() end
        end })
        api.nvim_create_autocmd('OptionSet', {group = group, callback = function() changed(true) end,
          pattern = {'readonly','modified','buflisted','buftype','winbar','tabline','showtabline','laststatus',
                     'fileencoding','fileformat','expandtab','shiftwidth','tabstop','filetype','bomb'}})
        changed()
        """#

    // Keep validation and the non-forced action in the same editor turn.
    // Autocommands can still run inside API calls, so validate again afterwards.
    private static let workspaceCommand = #"""
        local op, id, target, paths = ...
        local api = vim.api
        if op == 'create' then vim.cmd('silent tabnew'); return end
        if op == 'tab_buffer' then
          assert(id > 0 and api.nvim_buf_is_valid(id) and vim.bo[id].buflisted, 'Buffer is no longer listed')
          if api.nvim_win_get_config(0).relative ~= '' then vim.cmd('wincmd p') end
          -- `:tab split` adds no empty buffer, unlike `:tabnew`.
          vim.cmd('silent tab split')
          api.nvim_win_set_buf(0, id)
          return
        end
        if op == 'drop' then
          for _, path in ipairs(paths) do
            assert(type(path) == 'string' and path:sub(1, 1) == '/' and not path:find('%z'),
                   'Dropped files need absolute paths')
          end
          if id > 0 and api.nvim_win_is_valid(id) and api.nvim_win_get_tabpage(id) == api.nvim_get_current_tabpage()
              and api.nvim_win_get_config(id).relative == '' then
            api.nvim_set_current_win(id)
          elseif api.nvim_win_get_config(0).relative ~= '' then
            vim.cmd('wincmd p')
          end
          -- Each file in turn, so all become file tabs and the last is shown.
          for i, path in ipairs(paths) do
            vim.cmd(((i == 1 and target) and 'vsplit ' or 'edit ') .. vim.fn.fnameescape(path))
          end
          return
        end
        if op == 'reorder_file' then
          assert(id > 0 and api.nvim_buf_is_valid(id) and vim.bo[id].buflisted, 'Buffer is no longer listed')
          -- Neovim has no buffer order, so the strips' order lives here. Files
          -- missing from it keep buffer-number order after the ordered ones.
          local rank = {}
          for i, b in ipairs(_G.__picovim_file_order or {}) do rank[b] = rank[b] or i end
          local files = {}
          for _, b in ipairs(api.nvim_list_bufs()) do
            if b ~= id and vim.bo[b].buflisted then files[#files + 1] = b end
          end
          local position = {}
          for i, b in ipairs(files) do position[b] = i end
          table.sort(files, function(a, b)
            local ra, rb = rank[a] or math.huge, rank[b] or math.huge
            if ra ~= rb then return ra < rb end
            return position[a] < position[b]
          end)
          table.insert(files, math.max(1, math.min(#files + 1, target + 1)), id)
          _G.__picovim_file_order = files
          return
        end
        if op == 'select' or op == 'move' or op == 'close' or op == 'reorder' then
          assert(id > 0 and api.nvim_tabpage_is_valid(id), 'Workspace is no longer open')
          if op == 'close' then
            assert(#api.nvim_list_tabpages() > 1, 'Use Close Window for the last workspace')
            local elsewhere = {}
            for _, win in ipairs(api.nvim_list_wins()) do
              if api.nvim_win_get_tabpage(win) ~= id then elsewhere[api.nvim_win_get_buf(win)] = true end
            end
            for _, win in ipairs(api.nvim_tabpage_list_wins(id)) do
              local b = api.nvim_win_get_buf(win)
              if vim.bo[b].modified then
                assert(elsewhere[b], 'Save the modified buffer before closing its last visible workspace')
              end
            end
            vim.cmd('silent tabclose ' .. api.nvim_tabpage_get_number(id))
            return
          end
          api.nvim_set_current_tabpage(id)
          assert(api.nvim_get_current_tabpage() == id, 'Workspace changed during selection')
          if op == 'reorder' then
            -- `:tabmove N` puts the tab after tab N, counted with it in place.
            local n, count = api.nvim_tabpage_get_number(id), #api.nvim_list_tabpages()
            local to = math.max(0, math.min(count - 1, target))
            if to + 1 < n then vim.cmd('silent tabmove ' .. to)
            elseif to + 1 > n then vim.cmd('silent tabmove ' .. (to + 1)) end
            return
          end
          if op == 'move' then
            local n, count = api.nvim_tabpage_get_number(id), #api.nvim_list_tabpages()
            if target and n > 1 then vim.cmd('silent -tabmove')
            elseif not target and n < count then vim.cmd('silent +tabmove') end
          end
          return
        end

        local function check_target()
          assert(target > 0 and api.nvim_win_is_valid(target)
            and api.nvim_win_get_tabpage(target) == api.nvim_get_current_tabpage()
            and api.nvim_win_get_config(target).relative == '', 'Split is no longer available')
          assert(id > 0 and api.nvim_buf_is_valid(id) and vim.bo[id].buflisted, 'Buffer is no longer listed')
        end
        check_target()
        if op == 'show' then
          api.nvim_set_current_win(target)
          check_target()
          assert(api.nvim_get_current_win() == target, 'Focus changed during selection')
          api.nvim_win_set_buf(target, id)
          return
        end

        local function closable(allow_target)
          assert(vim.bo[id].buflisted and vim.bo[id].buftype == '', 'Use Neovim to close a special buffer')
          assert(not vim.bo[id].modified, 'Save the file before closing it')
          for _, win in ipairs(api.nvim_list_wins()) do
            assert((allow_target and win == target) or api.nvim_win_get_buf(win) ~= id,
                   'File is displayed in another split or workspace')
          end
        end
        closable(true)
        if api.nvim_win_get_buf(target) == id then
          local replacement
          for _, b in ipairs(api.nvim_list_bufs()) do
            if b ~= id and vim.bo[b].buflisted and vim.bo[b].buftype == '' then
              replacement = b
              break
            end
          end
          if not replacement then replacement = api.nvim_create_buf(true, false) end
          check_target()
          closable(true)
          assert(api.nvim_win_get_buf(target) == id, 'Split changed before closing the file')
          api.nvim_win_set_buf(target, replacement)
        end
        if not api.nvim_buf_is_valid(id) then return end
        closable(false)
        api.nvim_buf_delete(id, {force=false})
        """#
}
