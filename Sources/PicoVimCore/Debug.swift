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

/// What a paused nvim-dap session shows: the stopped thread's frames and
/// the current frame's scopes, read from nvim-dap's own session.
package struct DebugInspection: Equatable, Sendable {
    package struct Frame: Equatable, Sendable {
        package let id: Int
        package let name: String
        package let path: String
        package let line: Int
        package let current: Bool

        package init(id: Int, name: String, path: String = "", line: Int = 0, current: Bool = false) {
            self.id = id
            self.name = name
            self.path = path
            self.line = line
            self.current = current
        }
    }

    package struct Variable: Equatable, Sendable {
        package let name: String
        package let value: String
        package let type: String
        /// Non-zero when it has children, fetched with `debugVariables`.
        package let reference: Int

        package init(name: String, value: String, type: String = "", reference: Int = 0) {
            self.name = name
            self.value = value
            self.type = type
            self.reference = reference
        }
    }

    package struct Scope: Equatable, Sendable {
        package let name: String
        package let reference: Int
        /// Expensive scopes are fetched only when asked for.
        package let expensive: Bool
        package let variables: [Variable]

        package init(name: String, reference: Int, expensive: Bool = false, variables: [Variable] = []) {
            self.name = name
            self.reference = reference
            self.expensive = expensive
            self.variables = variables
        }
    }

    package var active = false
    package var stopped = false
    package var thread = ""
    package var frames: [Frame] = []
    package var scopes: [Scope] = []
    /// nvim-dap-ui's scopes or stacks window is open, so PicoVim stands aside.
    package var dapUI = false

    package init(
        active: Bool = false, stopped: Bool = false, thread: String = "", frames: [Frame] = [], scopes: [Scope] = [],
        dapUI: Bool = false
    ) {
        self.active = active
        self.stopped = stopped
        self.thread = thread
        self.frames = frames
        self.scopes = scopes
        self.dapUI = dapUI
    }

    static func variables(_ value: Value?) -> [Variable] {
        guard case .array(let list)? = value else { return [] }
        return list.compactMap { item in
            guard case .map(let v) = item, case .string(let name)? = v["name"] else { return nil }
            var value = ""
            var type = ""
            var reference = 0
            if case .string(let text)? = v["value"] { value = text }
            if case .string(let text)? = v["type"] { type = text }
            if case .int(let number)? = v["reference"] { reference = number }
            return Variable(name: name, value: value, type: type, reference: reference)
        }
    }

    init(_ value: Value) {
        guard case .map(let info) = value else { return }
        active = info["active"] == .bool(true)
        stopped = info["stopped"] == .bool(true)
        dapUI = info["dapui"] == .bool(true)
        if case .string(let text)? = info["thread"] { thread = text }
        if case .array(let list)? = info["frames"] {
            frames = list.compactMap { item in
                guard case .map(let f) = item, case .int(let id)? = f["id"] else { return nil }
                var name = ""
                var path = ""
                var line = 0
                if case .string(let text)? = f["name"] { name = text }
                if case .string(let text)? = f["path"] { path = text }
                if case .int(let number)? = f["line"] { line = number }
                return Frame(id: id, name: name, path: path, line: line, current: f["current"] == .bool(true))
            }
        }
        if case .array(let list)? = info["scopes"] {
            scopes = list.compactMap { item in
                guard case .map(let s) = item, case .string(let name)? = s["name"] else { return nil }
                var reference = 0
                if case .int(let number)? = s["reference"] { reference = number }
                return Scope(
                    name: name, reference: reference, expensive: s["expensive"] == .bool(true),
                    variables: Self.variables(s["variables"]))
            }
        }
    }
}

extension NeovimSession {
    /// The current nvim-dap session's stopped thread and current frame.
    package func debugInspection() async throws -> DebugInspection {
        DebugInspection(try await rpc.call("nvim_exec_lua", [.string(Self.inspectScript), .array([])]))
    }

    /// The children of a variable or scope, by its `variablesReference`.
    package func debugVariables(_ reference: Int) async throws -> [DebugInspection.Variable] {
        DebugInspection.variables(
            try await rpc.call("nvim_exec_lua", [.string(Self.variablesScript), .array([.int(reference)])]))
    }

    /// Makes `frame` current as nvim-dap's own frames list does: the editor
    /// jumps there and the scopes follow. Neovim's error, or empty.
    package func selectDebugFrame(_ id: Int) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local id = ...
                    local dap = package.loaded.dap
                    local session = dap and dap.session()
                    if not session then return 'No debug session' end
                    local thread = session.stopped_thread_id and session.threads[session.stopped_thread_id]
                    for _, frame in ipairs(thread and thread.frames or {}) do
                      if frame.id == id then
                        local ok, err = pcall(session._frame_set, session, frame)
                        return ok and '' or tostring(err)
                      end
                    end
                    return 'That frame is gone'
                    """),
                .array([.int(id)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let variableFields = #"""
        local function variable(v)
          return {
            name = tostring(v.name or ''), value = tostring(v.value or ''):gsub('\n', ' '):sub(1, 500),
            type = tostring(v.type or ''), reference = tonumber(v.variablesReference) or 0,
          }
        end
        """#

    private static let inspectScript =
        variableFields + "\n"
            + #"""
            local dap = package.loaded.dap
            local session = dap and dap.session()
            if not session then return { active = false } end
            local dapui = false
            for _, window in ipairs(vim.api.nvim_list_wins()) do
              local filetype = vim.bo[vim.api.nvim_win_get_buf(window)].filetype
              if filetype == 'dapui_scopes' or filetype == 'dapui_stacks' then dapui = true end
            end
            local result = { active = true, stopped = session.stopped_thread_id ~= nil, frames = {}, scopes = {},
                             thread = '', dapui = dapui }
            local thread = session.stopped_thread_id and session.threads[session.stopped_thread_id]
            local current = session.current_frame
            if thread then
              result.thread = tostring(thread.name or '')
              -- Stack traces arrive just after the stop; wait briefly for them.
              vim.wait(1000, function() return thread.frames ~= nil end, 10)
              for _, frame in ipairs(thread.frames or {}) do
                local source = frame.source or {}
                result.frames[#result.frames + 1] = {
                  id = frame.id, name = tostring(frame.name or ''), path = tostring(source.path or source.name or ''),
                  line = tonumber(frame.line) or 0, current = current ~= nil and current.id == frame.id,
                }
              end
            end
            if current then
              vim.wait(1000, function()
                if not current.scopes then return false end
                for _, scope in ipairs(current.scopes) do
                  if not scope.expensive and scope.variables == nil then return false end
                end
                return true
              end, 10)
              for _, scope in ipairs(current.scopes or {}) do
                local variables = {}
                for _, v in ipairs(scope.variables or {}) do variables[#variables + 1] = variable(v) end
                result.scopes[#result.scopes + 1] = {
                  name = tostring(scope.name or ''), reference = tonumber(scope.variablesReference) or 0,
                  expensive = scope.expensive == true, variables = variables,
                }
              end
            end
            return result
            """#

    private static let variablesScript =
        variableFields + "\n"
            + #"""
            local reference = ...
            local dap = package.loaded.dap
            local session = dap and dap.session()
            if not session or reference == 0 then return {} end
            local done, found = false, {}
            session:request('variables', { variablesReference = reference }, function(_, response)
              found = response and response.variables or {}
              done = true
            end)
            vim.wait(2000, function() return done end, 10)
            local out = {}
            for _, v in ipairs(found) do out[#out + 1] = variable(v) end
            return out
            """#
}
