/// What which-key would show in its popup: the keys typed so far and the
/// keys that can follow them. Empty `items` means the popup closed.
package struct KeyHints: Equatable, Sendable {
    package struct Item: Equatable, Sendable {
        /// As which-key shows it, after its `replace.key` rules.
        package let key: String
        /// The keys to send to choose it, after `prefix`, in key notation.
        package let input: String
        package let description: String
        /// A group: choosing it shows the keys under it.
        package let group: Bool

        package init(key: String, input: String, description: String, group: Bool) {
            self.key = key
            self.input = input
            self.description = description
            self.group = group
        }
    }

    /// The keys typed so far, such as `<Space>`.
    package let prefix: String
    /// The mode which-key was triggered in: `n`, `x`, `o`, `i`…
    package let mode: String
    package let items: [Item]
    /// 1 or -1 when which-key's own keys scroll the same list on or back.
    package let scroll: Int

    package init(prefix: String, mode: String, items: [Item], scroll: Int = 0) {
        self.scroll = scroll
        self.prefix = prefix
        self.mode = mode
        self.items = items
    }

    init(_ info: [String: Value]) {
        func text(_ value: Value?) -> String {
            if case .string(let text)? = value { return text }
            return ""
        }
        var items: [Item] = []
        // Each item as [key, input, description, group (0 or 1)].
        if case .array(let values)? = info["items"] {
            items = values.prefix(400).compactMap { value in
                guard case .array(let parts) = value, parts.count == 4, case .int(let group) = parts[3] else {
                    return nil
                }
                return Item(key: text(parts[0]), input: text(parts[1]), description: text(parts[2]), group: group == 1)
            }
        }
        var scroll = 0
        if case .int(let value)? = info["scroll"] { scroll = value.signum() }
        self.init(prefix: text(info["prefix"]), mode: text(info["mode"]), items: items, scroll: scroll)
    }
}

extension NeovimSession {
    /// While `enabled`, which-key's popup opens hidden and `picovim_whichkey`
    /// carries its list instead; an empty list follows when it closes.
    /// which-key still reads the keys, so Escape, Backspace and every key
    /// work as in its own popup. If which-key is not loaded yet, the wrap
    /// waits in `package.preload` for its view module.
    ///
    /// This relies on which-key v3 internals (`which-key.view`'s `show` and
    /// `hide`, `which-key.layout`'s `new`, `which-key.win`'s `show`), checked
    /// by the pinned `whichkey` scenario. If they change, the wrap is skipped
    /// and which-key draws its own popup.
    package func watchKeyHints(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.keyHintScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    static let keyHintScript = """
        local channel, enabled = ...
        local key = '__picovim_whichkey_' .. channel
        if _G[key] then _G[key].stop() end
        _G[key] = nil
        if not enabled then return end

        local self = {}
        local restore = nil
        local shown = false
        local function notify(payload) pcall(vim.rpcnotify, channel, 'picovim_whichkey', payload) end

        local function wrap(View)
          local Layout = package.loaded['which-key.layout'] or require('which-key.layout')
          local Win = package.loaded['which-key.win'] or require('which-key.win')
          local State = package.loaded['which-key.state'] or require('which-key.state')
          local show, hide, scroll = View.show, View.hide, View.scroll
          local last
          if type(show) ~= 'function' or type(hide) ~= 'function' or type(Layout.new) ~= 'function'
            or type(Win.show) ~= 'function' then
            return
          end
          View.show = function(...)
            local rows
            local new, open = Layout.new, Win.show
            Layout.new = function(opts)
              rows = opts and opts.rows
              return new(opts)
            end
            -- The float opens, and stays, hidden: Neovim never draws it.
            Win.show = function(win, opts)
              opts = opts or {}
              opts.hide = true
              return open(win, opts)
            end
            local ok, err = pcall(show, ...)
            Layout.new, Win.show = new, open
            if not ok then error(err, 0) end
            local state = State.state
            if not (rows and state and View.valid()) then return end
            local items = {}
            for index, item in ipairs(rows) do
              if index > 400 then break end
              items[#items + 1] = {
                tostring(item.key or ''), tostring(item.raw_key or item.key or ''),
                tostring(item.desc or ''), item.group and 1 or 0,
              }
            end
            shown = true
            last = { prefix = state.node and state.node.keys or '', mode = state.mode and state.mode.mode or '',
              items = items }
            notify(last)
          end
          if type(scroll) == 'function' then
            View.scroll = function(up, ...)
              if shown and last then
                -- which-key shows its list again after a scroll: the same one.
                notify(vim.tbl_extend('force', last, { scroll = up and -1 or 1 }))
                return
              end
              return scroll(up, ...)
            end
          end
          View.hide = function(...)
            hide(...)
            if shown then
              shown = false
              notify({ items = {} })
            end
          end
          restore = function()
            View.show, View.hide, View.scroll = show, hide, scroll
            -- A popup already open is hidden: close it, and which-key opens a
            -- visible one on its next key.
            pcall(hide)
            if shown then notify({ items = {} }) end
          end
        end

        local loaded = package.loaded['which-key.view']
        if type(loaded) == 'table' then
          pcall(wrap, loaded)
        else
          -- Wrap the module the moment which-key first loads it.
          -- LuaJIT refuses a nested require of the module being loaded, so
          -- this runs the loaders after package.preload itself.
          local function preload(name)
            package.preload[name] = nil
            local searchers = package.loaders or package.searchers
            for index = 2, #searchers do
              local found, extra = searchers[index](name)
              if type(found) == 'function' then
                local module = found(name, extra)
                if type(module) == 'table' and _G[key] == self then pcall(wrap, module) end
                return module
              end
            end
            error("module '" .. name .. "' not found")
          end
          self.preload = preload
          package.preload['which-key.view'] = preload
        end

        function self.stop()
          if package.preload['which-key.view'] == self.preload then package.preload['which-key.view'] = nil end
          if restore then restore() end
        end
        _G[key] = self
        """
}
