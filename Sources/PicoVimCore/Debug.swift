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

/// One of nvim-dap's breakpoints.
package struct DebugBreakpoint: Equatable, Sendable {
    package enum Change: Sendable {
        case remove(DebugBreakpoint)
        /// Stops only when the expression holds; empty for always.
        case condition(DebugBreakpoint, String)
        case clear
    }

    package var path = ""
    package var line = 0
    /// The line it is on.
    package var text = ""
    package var condition = ""
    package var hits = ""
    package var log = ""
    /// The debugger could not set it, and perhaps why.
    package var rejected = false
    package var message = ""

    init?(_ value: Value) {
        guard case .map(let map) = value, case .string(let path)? = map["path"], case .int(let line)? = map["line"]
        else { return nil }
        func text(_ key: String) -> String { if case .string(let text)? = map[key] { text } else { "" } }
        self.path = path
        self.line = line
        self.text = text("text")
        condition = text("condition")
        hits = text("hits")
        log = text("log")
        rejected = map["rejected"] == .bool(true)
        message = text("message")
    }
}

/// A watched expression's value in the current frame, or why it has none.
package struct DebugWatch: Equatable, Sendable {
    package var expression: String
    package var value = ""
    package var type = ""
    package var reference = 0
    package var error = ""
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
        /// How the debugger would write it as an expression, if it can.
        package let expression: String

        package init(name: String, value: String, type: String = "", reference: Int = 0, expression: String = "") {
            self.expression = expression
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
            var expression = ""
            if case .string(let text)? = v["expression"] { expression = text }
            return Variable(name: name, value: value, type: type, reference: reference, expression: expression)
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

    /// nvim-dap's breakpoints, with or without a session.
    package func debugBreakpoints() async throws -> [DebugBreakpoint] {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.breakpointsScript), .array([])])
        guard case .array(let list) = reply else { return [] }
        return list.compactMap(DebugBreakpoint.init)
    }

    /// Changes a breakpoint and tells every running session, as nvim-dap's
    /// own toggle does. Neovim's error, or empty.
    package func debugBreakpoint(_ change: DebugBreakpoint.Change) async throws -> String {
        let arguments: [Value] =
            switch change {
            case .remove(let point): [.string("remove"), .string(point.path), .int(point.line)]
            case .condition(let point, let text):
                [.string("condition"), .string(point.path), .int(point.line), .string(text)]
            case .clear: [.string("clear")]
            }
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.changeBreakpointScript), .array(arguments)])
        if case .string(let error) = reply { return error }
        return ""
    }

    /// Gives a variable a new value, as nvim-dap's own "Set" does: by its
    /// expression where the debugger can, else by the scope or variable
    /// holding it. Waits for the frame's variables to be read again. The
    /// debugger's error, or empty.
    package func debugSet(name: String, container: Int, expression: String, value: String) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(Self.setScript),
                .array([.string(name), .int(container), .string(expression), .string(value)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let setScript = #"""
        local name, container, expression, value = ...
        local dap = package.loaded.dap
        local session = dap and dap.session()
        local frame = session and session.current_frame
        if not frame or not session.stopped_thread_id then return 'The program is not paused' end
        for _, scope in ipairs(container == 0 and frame.scopes or {}) do
          for _, v in ipairs(scope.variables or {}) do
            if container == 0 and v.name == name then container = scope.variablesReference end
          end
        end
        local can = session.capabilities or {}
        local command, params
        if expression ~= '' and can.supportsSetExpression then
          command, params = 'setExpression', { expression = expression, value = value, frameId = frame.id }
        elseif container > 0 and can.supportsSetVariable then
          command, params = 'setVariable', { variablesReference = container, name = name, value = value }
        else
          return 'This debugger cannot change ' .. name
        end
        local done, failure = false, nil
        session:request(command, params, function(err)
          if err then
            local ok, text = pcall(function() return require('dap.utils').fmt_error(err) end)
            failure = tostring(ok and text or err.message or err)
          end
          done = true
        end)
        if not vim.wait(3000, function() return done end, 10) then return 'The debugger did not answer' end
        if failure then return failure end
        local before = frame.scopes
        session:_request_scopes(frame)
        vim.wait(1000, function()
          if not frame.scopes or frame.scopes == before then return false end
          for _, scope in ipairs(frame.scopes) do
            if not scope.expensive and scope.variables == nil then return false end
          end
          return true
        end, 10)
        return ''
        """#

    /// Evaluates expressions in the current frame, in order.
    package func debugWatch(_ expressions: [String]) async throws -> [DebugWatch] {
        guard !expressions.isEmpty else { return [] }
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.watchesScript), .array([.array(expressions.map { .string($0) })])])
        guard case .array(let list) = reply else { return [] }
        return zip(expressions, list).map { expression, item in
            var error = ""
            if case .map(let map) = item, case .string(let text)? = map["error"] { error = text }
            let value = DebugInspection.variables(.array([item])).first
            return DebugWatch(
                expression: expression, value: value?.value ?? "", type: value?.type ?? "",
                reference: value?.reference ?? 0, error: error)
        }
    }

    /// The last lines of nvim-dap's console, and a number that changes with
    /// them; nil when they have not changed since `tick`.
    package func debugConsole(since tick: Int = -1) async throws -> (tick: Int, lines: [String])? {
        let reply = try await rpc.call("nvim_exec_lua", [.string(Self.consoleScript), .array([.int(tick)])])
        guard case .array(let items) = reply, items.count == 2, case .int(let tick) = items[0],
            case .array(let lines) = items[1]
        else { return nil }
        return (tick, lines.compactMap { if case .string(let text) = $0 { text } else { nil } })
    }

    /// Runs a line as typed at nvim-dap's console: an expression, or one of
    /// its own commands such as `.help`. Neovim's error, or empty.
    package func debugExecute(_ text: String) async throws -> String {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local text = ...
                    if not package.loaded.dap then return 'nvim-dap is not loaded' end
                    local ok, err = pcall(function() require('dap.repl').execute(text) end)
                    return ok and '' or (tostring(err):gsub('^.-:%d+: ', ''))
                    """), .array([.string(text)]),
            ])
        if case .string(let error) = reply { return error }
        return ""
    }

    private static let breakpointsScript = #"""
        if not package.loaded.dap then return {} end
        local out = {}
        for buffer, list in pairs(require('dap.breakpoints').get()) do
          local path = vim.api.nvim_buf_get_name(buffer)
          for _, point in ipairs(list) do
            local text = vim.api.nvim_buf_get_lines(buffer, point.line - 1, point.line, false)[1] or ''
            local state = point.state or {}
            out[#out + 1] = {
              path = path, line = point.line, text = vim.trim(text):sub(1, 300),
              condition = tostring(point.condition or ''), hits = tostring(point.hitCondition or ''),
              log = tostring(point.logMessage or ''), rejected = state.verified == false,
              message = type(state.message) == 'string' and state.message or '',
            }
          end
        end
        table.sort(out, function(a, b)
          if a.path ~= b.path then return a.path < b.path end
          return a.line < b.line
        end)
        return out
        """#

    private static let changeBreakpointScript = #"""
        local action, path, line, text = ...
        local dap = package.loaded.dap
        if not dap then return 'nvim-dap is not loaded' end
        local ok, err = pcall(function()
          if action == 'clear' then return dap.clear_breakpoints() end
          local breakpoints = require('dap.breakpoints')
          for buffer, list in pairs(breakpoints.get()) do
            if vim.api.nvim_buf_get_name(buffer) == path then
              for _, point in ipairs(list) do
                if point.line == line then
                  if action == 'remove' then
                    breakpoints.remove(buffer, line)
                  else
                    breakpoints.set({
                      condition = text ~= '' and text or nil, hit_condition = point.hitCondition,
                      log_message = point.logMessage,
                    }, buffer, line)
                  end
                  local now = breakpoints.get(buffer)
                  local function tell(sessions)
                    for _, session in pairs(sessions) do
                      session:set_breakpoints(now)
                      tell(session.children or {})
                    end
                  end
                  return tell(dap.sessions())
                end
              end
            end
          end
          error('That breakpoint is gone', 0)
        end)
        return ok and '' or (tostring(err):gsub('^.-:%d+: ', ''))
        """#

    private static let watchesScript =
        variableFields + "\n"
            + #"""
            local expressions = ...
            local dap = package.loaded.dap
            local session = dap and dap.session()
            local out, left = {}, 0
            for index, expression in ipairs(expressions) do
              out[index] = { name = expression, error = 'not paused' }
              if session and session.stopped_thread_id and session.current_frame then
                out[index].error, left = 'no answer', left + 1
                session:evaluate({ expression = expression, context = 'watch' }, function(err, response)
                  left = left - 1
                  if err then
                    local ok, text = pcall(function() return require('dap.utils').fmt_error(err) end)
                    out[index] = { name = expression, error = tostring(ok and text or err.message or err) }
                  elseif response then
                    out[index] = variable({
                      name = expression, value = response.result, type = response.type,
                      variablesReference = response.variablesReference,
                    })
                  end
                end)
              end
            end
            vim.wait(2000, function() return left == 0 end, 10)
            return out
            """#

    private static let consoleScript = #"""
        local tick = ...
        if not package.loaded.dap then return { 0, {} } end
        for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].filetype == 'dap-repl' then
            local now = vim.api.nvim_buf_get_changedtick(buffer)
            if now == tick then return vim.NIL end
            local lines = vim.api.nvim_buf_get_lines(buffer, -2001, -1, false)
            for index, line in ipairs(lines) do lines[index] = line:sub(1, 2000) end
            return { now, lines }
          end
        end
        return { 0, {} }
        """#

    private static let variableFields = #"""
        local function variable(v)
          return {
            name = tostring(v.name or ''), value = tostring(v.value or ''):gsub('\n', ' '):sub(1, 500),
            type = tostring(v.type or ''), reference = tonumber(v.variablesReference) or 0,
            expression = type(v.evaluateName) == 'string' and v.evaluateName or '',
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
