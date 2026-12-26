/// One window whose lines a plugin wrote as a list: a folder in oil.nvim, a
/// file tree (NERDTree, nvim-tree, neo-tree) or fugitive's blame, to draw as
/// native rows exactly over those lines; or an AI chat, to draw as formatted Markdown. Rows and columns are grid cells, 0-based.
package struct FolderWindow: Equatable, Sendable {
    package struct Entry: Equatable, Sendable {
        package let name: String
        /// Oil's type: `file`, `directory`, `link`, `socket`, `fifo`…; also
        /// `root` (with its path as `target`) and `up` lead a tree, `text` is any other line of one, and
        /// `commit` is a line of blame, with its hash as `target`.
        package let type: String
        /// Where a link points, or empty.
        package let target: String
        /// The user's Oil columns as Oil writes them, but not the icon.
        package let columns: [String]
        /// How deep a tree's entry sits, and whether its folder is open.
        package let depth: Int
        package let expanded: Bool?
        /// A tree's Git status, as one letter or the plugin's own symbol.
        package let badge: String
        /// Blame of the same commit as the line above.
        package let repeated: Bool

        package init(
            name: String, type: String, target: String = "", columns: [String] = [], depth: Int = 0,
            expanded: Bool? = nil, badge: String = "", repeated: Bool = false
        ) {
            self.name = name
            self.type = type
            self.target = target
            self.columns = columns
            self.depth = depth
            self.expanded = expanded
            self.badge = badge
            self.repeated = repeated
        }
    }

    package let window: Int
    /// The text area, without number columns or a window bar; with them while loading.
    package let row: Int
    package let column: Int
    package let width: Int
    package let height: Int
    package let path: String
    /// Oil is still reading the folder; there are no entries yet.
    package let loading: Bool
    /// The first entry's buffer line, 1-based, and the cursor's.
    package let top: Int
    package let cursor: Int
    package let current: Bool
    package let entries: [Entry]
    /// An AI chat's Markdown, in place of entries.
    package let chat: String?

    package init(
        window: Int, row: Int, column: Int, width: Int, height: Int, path: String, loading: Bool = false,
        top: Int = 1, cursor: Int = 1, current: Bool = true, entries: [Entry] = [],
        chat: String? = nil
    ) {
        self.window = window
        self.row = row
        self.column = column
        self.width = width
        self.height = height
        self.path = path
        self.loading = loading
        self.top = top
        self.cursor = cursor
        self.current = current
        self.entries = entries
        self.chat = chat
    }

    /// The same with the cursor on another line.
    package func moved(to cursor: Int) -> FolderWindow {
        FolderWindow(
            window: window, row: row, column: column, width: width, height: height, path: path, loading: loading,
            top: top, cursor: cursor, current: current, entries: entries, chat: chat)
    }

    init?(_ value: Value) {
        guard case .map(let fields) = value else { return nil }
        func number(_ key: String) -> Int? {
            if case .int(let value)? = fields[key] { return Int(clamping: value) }
            return nil
        }
        guard let window = number("window"), let row = number("row"), let column = number("column"),
            let width = number("width"), let height = number("height"), row >= 0, column >= 0, width > 0, height > 0
        else { return nil }
        var entries: [Entry] = []
        // Each entry as [name, type, target, depth, state, badge, column…];
        // state 1 is a closed folder or repeated blame, 2 an open folder.
        if case .array(let items)? = fields["entries"] {
            entries = items.prefix(1_000).compactMap { item in
                guard case .array(let parts) = item, parts.count >= 6 else { return nil }
                let texts = parts.map { (try? $0.text) ?? "" }
                let commit = texts[1] == "commit"
                var depth = 0
                if case .int(let value) = parts[3] { depth = min(max(0, Int(clamping: value)), 100) }
                return Entry(
                    name: texts[0], type: texts[1], target: texts[2], columns: Array(texts[6...]), depth: depth,
                    expanded: commit || parts[4] == .int(0) ? nil : parts[4] == .int(2), badge: texts[5],
                    repeated: commit && parts[4] == .int(1))
            }
        }
        self.init(
            window: window, row: row, column: column, width: width, height: height,
            path: (try? fields["path"]?.text) ?? "", loading: fields["loading"] == .bool(true),
            top: number("top") ?? 1, cursor: number("cursor") ?? 1, current: fields["current"] == .bool(true),
            entries: entries, chat: try? fields["chat"]?.text)
    }
}

package struct FolderSnapshot: Equatable, Sendable {
    package let windows: [FolderWindow]
    package let covers: [FoldSnapshot.Cover]

    package init(windows: [FolderWindow] = [], covers: [FoldSnapshot.Cover] = []) {
        self.windows = windows
        self.covers = covers
    }

    init(_ info: [String: Value]) {
        var windows: [FolderWindow] = []
        if case .array(let values)? = info["windows"] { windows = values.compactMap(FolderWindow.init) }
        self.init(windows: windows, covers: FoldSnapshot(info).covers)
    }
}

extension NeovimSession {
    /// Sends `picovim_folders` while `enabled`: the lines each ordinary
    /// window shows of an oil.nvim folder, NERDTree, nvim-tree, neo-tree's
    /// files, buffers or Git status, or fugitive's blame, or that Oil has been loading it
    /// for 200 ms (when Oil draws its own bar). A folder being edited, in
    /// Insert or Visual mode or with unsaved changes, is left out so Oil's
    /// text shows. The plugins' buffers and options are only read.
    ///
    /// With `chats`, it also sends the Markdown of an avante.nvim, codecompanion.nvim
    /// or CopilotChat.nvim conversation while the cursor is in another window.
    package func watchFolders(enabled: Bool, chats: Bool = false) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.folderScript),
                .array([.int(capabilities.channel), .bool(enabled), .bool(chats)]),
            ])
    }

    /// Moves the cursor to an entry and, if asked, opens it as Oil's own
    /// `select` or the plugin's own Return does.
    package func chooseFolderEntry(window: Int, line: Int, open: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local window, line, open = ...
                    local api = vim.api
                    if not api.nvim_win_is_valid(window) then return end
                    local buffer = api.nvim_win_get_buf(window)
                    local kind = vim.bo[buffer].filetype
                    if vim.tbl_contains({ 'markdown.Avante', 'codecompanion', 'copilot-chat' }, kind) then
                      return api.nvim_set_current_win(window)
                    end
                    local known = { oil = true, nerdtree = true, NvimTree = true, ['neo-tree'] = true, fugitiveblame = true }
                    if not known[kind] or line < 1 or line > api.nvim_buf_line_count(buffer) then return end
                    api.nvim_set_current_win(window)
                    local column = api.nvim_win_get_cursor(window)[2]
                    api.nvim_win_set_cursor(window, { line, column })
                    if not open then return end
                    if kind == 'oil' then return require('oil').select() end
                    api.nvim_feedkeys(api.nvim_replace_termcodes('<CR>', true, false, true), 'm', false)
                    """), .array([.int(window), .int(line), .bool(open)]),
            ])
    }

    private static let folderScript = #"""
        local channel, lists, chats = ...
        local enabled = lists or chats
        local api = vim.api
        local group = api.nvim_create_augroup('PicoVimFolders' .. channel, { clear = true })
        local key = '__picovim_folders_' .. channel
        _G[key] = (_G[key] or 0) + 1
        local generation = _G[key]
        local namespace = api.nvim_create_namespace('picovim_folders')
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_folders', payload) end
        if not enabled then
          pcall(api.nvim_set_decoration_provider, namespace, {})
          return notify({ windows = {} })
        end

        \#(NeovimSession.coversScript)

        local soon
        local since, read_rows = {}, {}

        -- The visible entries, or nil if a line isn't one Oil wrote.
        local function rows(buffer, first, last)
          local tick = api.nvim_buf_get_changedtick(buffer)
          local known = read_rows[buffer]
          if known and known.tick == tick and known.first == first and known.last == last then return known.rows end
          local oil, cache = require('oil'), require('oil.cache')
          local adapter = require('oil.util').get_adapter(buffer, true)
          local render = require('oil.columns')
          local columns = adapter and render.get_supported_columns(adapter) or {}
          local result = {}
          for line = first, last do
            local entry = oil.get_entry_on_line(buffer, line)
            if not entry or not entry.id then return nil end
            local target = type(entry.meta) == 'table' and entry.meta.link or ''
            local item = { entry.name, entry.type or 'file', type(target) == 'string' and target or '', 0, 0, '' }
            local raw = cache.get_entry_by_id(entry.id)
            for _, column in ipairs(columns) do
              if (type(column) == 'table' and column[1] or column) ~= 'icon' then
                local ok, chunk = pcall(render.render_col, adapter, column, raw, buffer)
                local text = ok and raw and (type(chunk) == 'table' and chunk[1] or chunk) or ''
                item[#item + 1] = type(text) == 'string' and vim.trim(text) or ''
              end
            end
            result[#result + 1] = item
          end
          read_rows[buffer] = { tick = tick, first = first, last = last, rows = result }
          return result
        end

        -- Git statuses such as ' M', '.M', '??' or 'A ' as one mark: a tick
        -- when all of it is staged, '!' for a conflict, else its letter.
        local function letter(codes)
          local staged, changed, conflict
          for _, code in ipairs(type(codes) == 'table' and codes or { codes }) do
            code = type(code) == 'string' and (#code == 1 and ' ' .. code or code) or ''
            local index, tree = code:match('^(.)(.)')
            if index == '?' or tree == '?' then
              changed = changed or 'U'
            elseif index and index ~= '!' then
              if index == 'U' or tree == 'U' or code == 'AA' or code == 'DD' then conflict = true end
              if tree:match('%a') then changed = changed or tree elseif index:match('%a') then staged = staged or index end
            end
          end
          return conflict and '!' or changed or staged and '✓' .. staged or ''
        end
        -- What else the plugin marks: cut, copied, unsaved, bookmarked, problems.
        local function note(...)
          local words = {}
          for index = 1, select('#', ...) do
            local word = select(index, ...)
            if type(word) == 'string' and word ~= '' then words[#words + 1] = word end
          end
          return table.concat(words, ', ')
        end
        local function try(read)
          local ok, value = pcall(read)
          return ok and value or nil
        end
        local severities = { 'error', 'warning' }
        local function root_row(path)
          path = #path > 1 and path:gsub('/$', '') or path
          local name = vim.fs.basename(path)
          return { name ~= '' and name or path, 'root', path, 0, 0, '' }
        end
        local readers = {}

        function readers.nerdtree(buffer, first, last)
          return api.nvim_buf_call(buffer, function()
            local root = vim.fn.eval('b:NERDTree.ui.getRootLineNum()')
            local up = vim.fn.eval('b:NERDTree.ui.UpDirLine()')
            local open = vim.g.NERDTreeDirArrowCollapsible or '▾'
            local result = {}
            for line = first, last do
              local text = vim.fn.getline(line)
              if line < root or text == '' then
                result[#result + 1] = { text == up and '..' or text, text == up and 'up' or 'text', '', 0, 0, '' }
              elseif line == root then
                result[#result + 1] = root_row(vim.fn.eval('b:NERDTree.root.path.str()'))
              else
                local name = vim.fn.eval(('b:NERDTree.ui._stripMarkup(getline(%d))'):format(line))
                local depth = vim.fn.eval(('b:NERDTree.ui._indentLevelFor(getline(%d))'):format(line))
                local folder = name:sub(-1) == '/'
                local flag = text:match('^[^%w%.]*%[([^%]]+)%]') or ''
                result[#result + 1] = { (name:gsub('/$', '')), folder and 'directory' or 'file',
                  text:match(' %-> (.+)$') or '', math.max(0, depth - 1),
                  folder and (text:find(open, 1, true) and 2 or 1) or 0, flag,
                  text:match('{[^{}]+}') and 'bookmark' or '' }
              end
            end
            return result
          end)
        end

        function readers.NvimTree(buffer, first, last)
          local core = require('nvim-tree.core')
          local tree = core.get_explorer()
          local start = core.get_nodes_starting_line()
          local nodes, lines, result = tree:get_nodes_by_line(start), api.nvim_buf_get_lines(buffer, 0, last, false), {}
          for line = first, last do
            local node = nodes[line]
            if not node then
              if line >= start then return nil end
              result[#result + 1] = line == 1 and start > 1 and root_row(tree.absolute_path)
                or { vim.trim(lines[line] or ''), 'text', '', 0, 0, '' }
            else
              local name, depth, top = node.name, 0, node
              -- Folders shown as one line, "a/b/c".
              while top.parent and top.parent.group_next == top do
                top = top.parent
                name = top.name .. '/' .. name
              end
              local parent = top.parent
              while parent and parent ~= tree do
                if not parent.group_next then depth = depth + 1 end
                parent = parent.parent
              end
              local folder = node.nodes ~= nil
              local ok, codes = pcall(node.get_git_xy, node)
              result[#result + 1] = { name, folder and 'directory' or node.type or 'file', node.link_to or '', depth,
                folder and (node.open and 2 or 1) or 0, letter(ok and codes or ''),
                note(try(function() return tree.clipboard:is_cut(node) and 'cut' or tree.clipboard:is_copied(node) and 'copied' end),
                  try(function() return tree.marks:get(node) and 'bookmark' end),
                  try(function()
                    local status = require('nvim-tree.diagnostics').get_diag_status(node)
                    return status and severities[status.value]
                  end)) }
            end
          end
          return result
        end

        readers['neo-tree'] = function(buffer, first, last, window)
          local source = vim.b[buffer].neo_tree_source
          if source ~= 'filesystem' and source ~= 'buffers' and source ~= 'git_status' then return nil end
          local state = require('neo-tree.sources.manager').get_state_for_window(window)
          local known, git = pcall(require, 'neo-tree.git')
          local result = {}
          for line = first, last do
            local node = state.tree:get_node(line)
            if not node then return nil end
            local folder, depth = node.type == 'directory', node:get_depth()
            if depth == 1 then
              result[#result + 1] = root_row(node.path or node.name)
            elseif not folder and node.type ~= 'file' then
              result[#result + 1] = { node.name or '', 'text', '', math.max(0, depth - 2), 0, '' }
            else
              local status
              if known and git.find_existing_status_code then
                local ok, code = pcall(git.find_existing_status_code, node.path, state.git_base_by_worktree)
                status = ok and code or nil
              end
              result[#result + 1] = { node.name, folder and 'directory' or 'file', node.is_link and node.link_to or '',
                math.max(0, depth - 2), folder and (node:is_expanded() and 2 or 1) or 0, letter(status),
                note(try(function() return ({ cut = 'cut', copy = 'copied' })[state.clipboard[node:get_id()].action] end),
                  try(function()
                    local info = require('neo-tree.utils').index_by_path(state.opened_buffers or {}, node.path)
                    return info and info.modified and 'unsaved'
                  end),
                  try(function()
                    local found = require('neo-tree.utils').index_by_path(state.diagnostics_lookup or {}, node:get_id())
                    return found and severities[found.severity_number]
                  end)) }
            end
          end
          return result
        end

        function readers.fugitiveblame(buffer, first, last)
          local result, before = {}, nil
          for index, line in ipairs(api.nvim_buf_get_lines(buffer, first - 1, last, false)) do
            local hash, inside = line:match('^%^?(%x+)[^%(]*%((.*)$')
            local author, day, time = (inside or ''):match('^(.-)%s+(%d%d%d%d%-%d%d%-%d%d)%s*(%d*:?%d*)')
            if not author then return nil end
            result[#result + 1] = { author, 'commit', hash, 0, index > 1 and hash == before and 1 or 0, '', day, time }
            before = hash
          end
          return result
        end

        -- A tree or blame, or nil where the plugin's own text should show.
        local function read_list(window, buffer, reader)
          if vim.wo[window].wrap then return nil end
          local current = window == api.nvim_get_current_win()
          if current and api.nvim_get_mode().mode:match('^[iRvVsS\22\19]') then return nil end
          local info = vim.fn.getwininfo(window)[1]
          local last = math.min(api.nvim_buf_line_count(buffer), info.topline + info.height - 1)
          local tick, known = api.nvim_buf_get_changedtick(buffer), read_rows[buffer]
          local entries
          if known and known.tick == tick and known.first == info.topline and known.last == last then
            entries = known.rows
          else
            entries = reader(buffer, info.topline, last, window)
            read_rows[buffer] = { tick = tick, first = info.topline, last = last, rows = entries }
          end
          return entries and {
            window = window, row = info.winrow - 1 + info.winbar, column = info.wincol - 1, width = info.width,
            height = info.height, path = vim.bo[buffer].filetype, current = current, top = info.topline,
            cursor = api.nvim_win_get_cursor(window)[1], entries = entries,
          }
        end

        -- An AI chat being read from another window: its last lines, which
        -- are Markdown. With the cursor in it, its own text and keys.
        local chat_types = { ['markdown.Avante'] = true, codecompanion = true, ['copilot-chat'] = true }
        local function read_chat(window, buffer)
          if window == api.nvim_get_current_win() then return nil end
          local info = vim.fn.getwininfo(window)[1]
          local tick, known = api.nvim_buf_get_changedtick(buffer), read_rows[buffer]
          if not known or known.tick ~= tick then
            local count = api.nvim_buf_line_count(buffer)
            local text = table.concat(api.nvim_buf_get_lines(buffer, math.max(0, count - 3000), -1, false), '\n')
            known = { tick = tick, text = text }
            read_rows[buffer] = known
          end
          if vim.trim(known.text) == '' then return nil end
          return {
            window = window, row = info.winrow - 1 + info.winbar, column = info.wincol - 1, width = info.width,
            height = info.height, path = vim.bo[buffer].filetype, current = false, chat = known.text,
            cursor = api.nvim_win_get_cursor(window)[1],
          }
        end

        local function read(window)
          local buffer = api.nvim_win_get_buf(window)
          if chat_types[vim.bo[buffer].filetype] then return chats and read_chat(window, buffer) or nil end
          if not lists then return nil end
          local reader = readers[vim.bo[buffer].filetype]
          if reader then return read_list(window, buffer, reader) end
          if vim.bo[buffer].filetype ~= 'oil' and not api.nvim_buf_get_name(buffer):match('^oil[%w%-]*://') then
            return nil
          end
          if not package.loaded['oil'] then return nil end
          local info = vim.fn.getwininfo(window)[1]
          local state = {
            window = window, row = info.winrow - 1 + info.winbar, column = info.wincol - 1 + info.textoff,
            width = info.width - info.textoff, height = info.height,
            path = require('oil').get_current_dir(buffer) or api.nvim_buf_get_name(buffer),
            current = window == api.nvim_get_current_win(),
          }
          if require('oil.loading').is_loading(buffer) then
            since[buffer] = since[buffer] or vim.uv.now()
            soon(100)
            if vim.uv.now() - since[buffer] < 200 then return nil end
            state.loading = true
            -- The number column would count the lines of Oil's bar.
            state.column, state.width = info.wincol - 1, info.width
            return state
          end
          since[buffer] = nil
          if vim.bo[buffer].filetype ~= 'oil' or vim.b[buffer].oil_rendering then return nil end
          -- Oil's own text while it is being edited.
          if vim.bo[buffer].modified or vim.wo[window].wrap then return nil end
          if state.current and api.nvim_get_mode().mode:match('^[iRvVsS\22\19]') then return nil end
          state.top = info.topline
          state.cursor = api.nvim_win_get_cursor(window)[1]
          local last = math.min(api.nvim_buf_line_count(buffer), info.topline + info.height - 1)
          if last == 1 and api.nvim_buf_get_lines(buffer, 0, 1, false)[1] == '' then
            if not vim.b[buffer].oil_ready then return nil end
            state.entries = {}
            return state
          end
          state.entries = rows(buffer, info.topline, last)
          return state.entries and state or nil
        end

        local last
        local function send()
          if _G[key] ~= generation then return end
          local windows = {}
          for _, window in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(window).relative == '' then
              local ok, state = pcall(read, window)
              if ok and state then windows[#windows + 1] = state end
            end
          end
          if #windows == 0 and not last then return end
          local payload = { windows = windows, covers = #windows > 0 and covers() or {} }
          if last and vim.deep_equal(last, payload) then return end
          last = #windows > 0 and payload or nil
          notify(payload)
        end

        local pending = {}
        soon = function(delay)
          if pending[delay] then return end
          pending[delay] = true
          local function run()
            pending[delay] = nil
            send()
          end
          if delay == 0 then vim.schedule(run) else vim.defer_fn(run, delay) end
        end
        api.nvim_set_decoration_provider(namespace, {
          on_win = function()
            if _G[key] == generation then soon(0) end
            return false
          end,
        })
        api.nvim_create_autocmd({ 'CursorMoved', 'ModeChanged', 'OptionSet', 'TextChanged', 'WinScrolled',
          'WinResized', 'WinEnter', 'WinClosed', 'BufEnter', 'BufWinEnter', 'FileType', 'TabEnter', 'VimResized',
          'CompleteChanged', 'CompleteDone' }, { group = group, callback = function() soon(0) end })
        api.nvim_create_autocmd('User', { group = group, pattern = 'OilEnter', callback = function() soon(0) end })
        api.nvim_create_autocmd('BufWipeout', { group = group, callback = function(event)
          since[event.buf], read_rows[event.buf] = nil, nil
        end })
        soon(0)
        """#
}
