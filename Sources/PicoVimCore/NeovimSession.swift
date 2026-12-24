import Foundation

public final class NeovimSession: Sendable {
    public let capabilities: Capabilities
    /// One consumer. A slow renderer receives the most recent complete frame.
    public var frames: AsyncThrowingStream<Frame, Error> { rpc.frames }
    /// One consumer. Subscribe to specific buffers with observe(_:).
    public var bufferEvents: AsyncThrowingStream<BufferEvent, Error> { rpc.bufferEvents }
    let rpc: RPCConnection

    /// Attached to a Neovim it did not start (`connect`).
    public let remote: Bool

    private init(rpc: RPCConnection, capabilities: Capabilities, remote: Bool = false) {
        self.rpc = rpc
        self.capabilities = capabilities
        self.remote = remote
    }

    /// Returns after UI attachment, so even a blocking startup prompt can receive input.
    /// `arguments` follow `--embed`, for example `["+42", "--", "/path/file"]`.
    /// Neovim loads them after attachment, as in a terminal.
    /// Launch stages for PicoVim's opt-in launch trace. Set once at process
    /// start, before any launch; nil otherwise.
    nonisolated(unsafe) public static var trace: ((String) -> Void)?

    public static func launch(
        executable: URL? = nil, arguments: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        directory: URL? = nil, width: Int = 80, height: Int = 24, requestTimeout: TimeInterval = 5,
        multigrid: Bool = false
    ) async throws -> NeovimSession {
        try LineGrid.validateSize(width: width, height: height)
        let prepared = try await prepare(
            executable: executable, arguments: arguments, environment: environment, directory: directory,
            requestTimeout: requestTimeout)
        return try await prepared.attach(width: width, height: height, multigrid: multigrid)
    }

    /// Starts Neovim without a UI. `--embed` reads no configuration and opens
    /// no file until one attaches, so discarding it instead leaves no trace.
    public static func prepare(
        executable: URL? = nil, arguments: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        directory: URL? = nil, requestTimeout: TimeInterval = 5
    ) async throws -> Prepared {
        guard requestTimeout.isFinite, requestTimeout > 0 else {
            throw NeovimError.transport("invalid request timeout")
        }
        try validateArguments(arguments)
        let url = try resolveExecutable(executable, environment: environment)

        NeovimSession.trace?("resolved executable")
        let rpc = try await RPCConnection.start(
            executable: url, arguments: arguments, environment: environment, directory: directory,
            timeout: requestTimeout)
        do {
            NeovimSession.trace?("process started")
            let capabilities = try await Capabilities(rpc.call("nvim_get_api_info"))
            NeovimSession.trace?("api info")
            return Prepared(rpc: rpc, capabilities: capabilities)
        } catch {
            await rpc.abortAndCollect(disposable: false)
            throw error
        }
    }

    /// A Neovim waiting for its UI. Attach or discard it, once.
    public struct Prepared: Sendable {
        let rpc: RPCConnection
        let capabilities: Capabilities

        /// Loads the configuration and files.
        public func attach(width: Int, height: Int, multigrid: Bool = false) async throws -> NeovimSession {
            do {
                try LineGrid.validateSize(width: width, height: height)
                try await rpc.attach(capabilities, width: width, height: height, multigrid: multigrid)
                NeovimSession.trace?("ui attached")
                return NeovimSession(rpc: rpc, capabilities: capabilities)
            } catch {
                await rpc.abortAndCollect(disposable: false)
                throw error
            }
        }

        public func discard() async { await rpc.abortAndCollect(disposable: false) }
    }

    /// Attaches to a Neovim that is already running with `--listen ADDRESS`
    /// (or the address in its `v:servername`): a Unix socket path, or
    /// `host:port` such as an SSH tunnel's local end. The window detaches
    /// rather than quitting it; `:qa` in the window still quits the server.
    public static func connect(
        address: String, width: Int = 80, height: Int = 24, requestTimeout: TimeInterval = 5,
        multigrid: Bool = false
    ) async throws -> NeovimSession {
        try LineGrid.validateSize(width: width, height: height)
        guard !address.isEmpty, !address.contains("\0") else { throw NeovimError.transport("No server address") }
        let rpc = try await RPCConnection.connect(address: address, timeout: requestTimeout)
        do {
            let capabilities = try await Capabilities(rpc.call("nvim_get_api_info"))
            try await rpc.attach(capabilities, width: width, height: height, multigrid: multigrid)
            return NeovimSession(rpc: rpc, capabilities: capabilities, remote: true)
        } catch {
            rpc.abort()
            throw error
        }
    }

    /// Leaves a connected Neovim running: detaches this UI and closes the socket.
    public func detach() async throws {
        _ = try? await rpc.call("nvim_ui_detach")
        rpc.abort()
    }

    static func resolveExecutable(_ executable: URL?, environment: [String: String]) throws -> URL {
        let candidates: [URL]
        if let executable {
            candidates = [executable]
        } else if let override = environment["PICOVIM_NVIM"] {
            guard override.hasPrefix("/") else { throw NeovimError.executableNotFound(override) }
            candidates = [URL(fileURLWithPath: override)]
        } else {
            let directories = searchPath(environment)
            candidates = directories.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("nvim") }
        }
        let files = FileManager.default
        for url in candidates where url.isFileURL && files.isExecutableFile(atPath: url.path) {
            var directory: ObjCBool = false
            if files.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue { return url }
        }
        throw NeovimError.executableNotFound(executable?.path ?? environment["PICOVIM_NVIM"] ?? "nvim in PATH")
    }

    /// PATH first, then common install locations. A Finder launch may have
    /// only the system directories, and version managers live in the home folder.
    static func searchPath(_ environment: [String: String]) -> [String] {
        var directories = environment["PATH", default: ""].split(separator: ":").map(String.init)
        #if os(macOS)
            directories += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        #endif
        if let home = environment["HOME"], home.hasPrefix("/") {
            for relative in [".local/bin", ".local/share/bob/nvim-bin", "bin", ".nix-profile/bin"] {
                directories.append((home as NSString).appendingPathComponent(relative))
            }
        }
        directories.append("/run/current-system/sw/bin")
        var seen = Set<String>()
        return directories.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    /// Options that replace the embedded UI, start a server or exit at once
    /// cannot share the RPC channel. Files and commands are fine.
    static func validateArguments(_ arguments: [String]) throws {
        let refused: Set<String> = [
            "--embed", "--headless", "--listen", "--api-info", "-e", "-E", "-es", "-Es", "-s", "-l", "-v", "-h",
            "--version", "--help", "-",
        ]
        var options = true
        for argument in arguments {
            guard !argument.contains("\0") else {
                throw NeovimError.incompatible("Neovim arguments cannot contain NUL bytes")
            }
            if options && argument == "--" {
                options = false
            } else if options && (refused.contains(argument) || argument.hasPrefix("--remote")) {
                throw NeovimError.incompatible("PicoVim cannot pass \(argument) to an embedded Neovim")
            }
        }
    }

    package func setFocus(_ focused: Bool) async throws {
        if capabilities.supportsFocus {
            try await rpc.call("nvim_ui_set_focus", [.bool(focused)])
        }
    }

    /// Hit-enter, more and confirmation prompts can block deferred commands.
    /// The fast mode query distinguishes them even when the cursor style is shared.
    package func awaitingPromptInput() async throws -> Bool {
        guard case .map(let info) = try await rpc.call("nvim_get_mode"), case .string(let mode) = info["mode"] else {
            throw NeovimError.malformed("missing current mode")
        }
        return mode == "r" || mode == "rm" || mode == "r?"
    }

    public func state() async throws -> EditorState {
        try await workspaceState(reusing: nil)
    }

    // Only a layout notification with an unchanged metadata revision can
    // supply a previous list. Check for membership churn again in Neovim.
    package func workspaceState(reusing buffers: [EditorState.Buffer]?) async throws -> EditorState {
        var hints: [Value] = []
        if let buffers, let last = buffers.last {
            hints = [.int(buffers.count), .int(last.id.rawValue)]
        }
        let response = try await rpc.call("nvim_exec_lua", [.string(EditorState.query), .array(hints)])
        return try EditorState(response, reusing: buffers)
    }

    package func activity() async -> (requests: Int, workspaceInvalidations: UInt64) {
        await rpc.activity()
    }

    /// Send Neovim key notation, including <Esc> or <LT>. Acceptance is asynchronous.
    public func input(_ keys: String) async throws {
        var bytes = InputBytes(keys)
        while let chunk = bytes.next {
            let count = try await rpc.call("nvim_input", [.binary(chunk)]).number
            try bytes.accept(count, offered: chunk.count)
            if !bytes.isEmpty {
                // Give Neovim a turn to consume its bounded low-level queue.
                try await rpc.call("nvim_win_get_buf", [.int(0)])
            }
        }
    }

    public func resize(width: Int, height: Int) async throws {
        try LineGrid.validateSize(width: width, height: height)
        try await rpc.call("nvim_ui_try_resize", [.int(width), .int(height)])
    }

    public func observe(_ buffer: BufferID) async throws {
        let attached = try await rpc.call("nvim_buf_attach", [.int(buffer.rawValue), .bool(false), .map([:])]).flag
        guard attached else { throw NeovimError.transport("cannot observe unloaded buffer \(buffer.rawValue)") }
    }

    public func stopObserving(_ buffer: BufferID) async throws {
        try await rpc.call("nvim_buf_detach", [.int(buffer.rawValue)])
    }

    public func lines(in buffer: BufferID, from start: Int, to end: Int) async throws -> [String] {
        let values = try await rpc.call(
            "nvim_buf_get_lines", [.int(buffer.rawValue), .int(start), .int(end), .bool(true)])
        return try values.elements().map { try $0.text }
    }

    public func show(_ buffer: BufferID, in window: WindowID) async throws {
        try await rpc.call("nvim_win_set_buf", [.int(window.rawValue), .int(buffer.rawValue)])
    }

    public func select(_ tabpage: TabpageID) async throws {
        try await rpc.call("nvim_set_current_tabpage", [.int(tabpage.rawValue)])
    }

    /// A refused quit throws the original Neovim error and leaves the session open.
    public func shutdown(discardChanges: Bool = false) async throws {
        // A nested event loop can run :qall before handling accepted input.
        // Peek without consuming any keys in the same command as the quit.
        // Older Neovim versions can block on hit-enter before returning E37.
        // :silent (without !) keeps RPC errors and normal quit protections.
        let quit = "if getchar(1) | throw 'Neovim still has queued input. Try closing again.' | endif | silent qall"
        try await rpc.call("nvim_command", [.string(discardChanges ? "qall!" : quit)], quitting: true)
    }

    /// Only for automatically created profiles in tests and probes. Preserve
    /// the original error if a prompt or plugin blocks an explicit discard.
    package func discardFixture() async throws {
        do {
            try await shutdown(discardChanges: true)
        } catch {
            await rpc.abortAndCollect(disposable: true)
            throw error
        }
    }
}

extension NeovimSession {
    /// Runs a Lua expression in Neovim and returns it as text, for
    /// measurement tools.
    package func evaluate(lua expression: String) async throws -> String {
        let reply = try await rpc.call("nvim_exec_lua", [.string("return tostring(\(expression))"), .array([])])
        if case .string(let text) = reply { return text }
        return ""
    }
}
