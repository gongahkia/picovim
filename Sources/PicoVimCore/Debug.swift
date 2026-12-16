/// An nvim-dap session as the debug toolbar shows it.
package struct DebugState: Equatable, Sendable {
    package var active = false
    /// Paused at a breakpoint or step, rather than running.
    package var stopped = false
    /// The configuration's name, such as "Launch file".
    package var name = ""
    /// Why it stopped: "breakpoint", "step", "exception".
    package var reason = ""

    package init(active: Bool = false, stopped: Bool = false, name: String = "", reason: String = "") {
        self.active = active
        self.stopped = stopped
        self.name = name
        self.reason = reason
    }

    init?(_ arguments: [Value]) {
        guard arguments.count == 1, case .map(let info) = arguments[0] else { return nil }
        active = info["active"] == .bool(true)
        stopped = info["stopped"] == .bool(true)
        if case .string(let value)? = info["name"] { name = String(value.prefix(200)) }
        if case .string(let value)? = info["reason"] { reason = String(value.prefix(100)) }
    }
}

/// The toolbar's buttons, each an nvim-dap function.
package enum DebugAction: String, Sendable, CaseIterable {
    case `continue`
    case pause
    case stepOver = "step_over"
    case stepInto = "step_into"
    case stepOut = "step_out"
    case restart
    case terminate
}

extension NeovimSession {
    /// Follows nvim-dap sessions through its listeners and reports them as
    /// `picovim_debug`. nvim-dap often loads lazily, so until it is loaded a
    /// cheap timer looks for it. Call with false to remove the listeners.
    package func watchDebug(enabled: Bool) async throws {
        try await rpc.call(
            "nvim_exec_lua", [.string(Self.watchScript), .array([.int(capabilities.channel), .bool(enabled)])])
    }

    /// Runs a dap function; returns Neovim's error, or empty.
    package func debug(_ action: DebugAction) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    "local name = ... local ok, err = pcall(function() require('dap')[name]() end) return ok and '' or (tostring(err):gsub('^.-:%d+: ', ''))"
                ),
                .array([.string(action.rawValue)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let watchScript = #"""
        local channel, enabled = ...
        local key = 'picovim' .. channel
        local state = _G.__picovim_debug or {}
        _G.__picovim_debug = state
        if state.timer then
          state.timer:stop()
          state.timer:close()
          state.timer = nil
        end
        local function detach(dap)
          for _, when in ipairs({ 'after', 'before' }) do
            for _, list in pairs(dap.listeners[when]) do
              if type(list) == 'table' then list[key] = nil end
            end
          end
        end
        if not enabled then
          if package.loaded.dap then detach(package.loaded.dap) end
          return
        end
        local function send(active, stopped, reason)
          local dap = package.loaded.dap
          local session = dap and dap.session()
          local name = session and session.config and session.config.name or ''
          pcall(vim.rpcnotify, channel, 'picovim_debug',
            { active = active, stopped = stopped, name = name, reason = reason or '' })
        end
        local function attach(dap)
          local after = dap.listeners.after
          after.event_initialized[key] = function() send(true, false) end
          after.event_continued[key] = function() send(true, false) end
          after.event_stopped[key] = function(_, body) send(true, true, body and body.reason) end
          local function ended()
            vim.schedule(function()
              local session = dap.session()
              send(session ~= nil, false)
            end)
          end
          after.event_terminated[key] = ended
          after.event_exited[key] = ended
          after.disconnect[key] = ended
          send(dap.session() ~= nil, false)
        end
        if package.loaded.dap then
          attach(package.loaded.dap)
          return
        end
        local timer = vim.uv.new_timer()
        state.timer = timer
        timer:start(1000, 1000, vim.schedule_wrap(function()
          if not package.loaded.dap or state.timer ~= timer then return end
          timer:stop()
          timer:close()
          state.timer = nil
          attach(package.loaded.dap)
        end))
        """#
}
