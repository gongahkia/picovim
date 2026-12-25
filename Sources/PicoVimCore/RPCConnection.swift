import Foundation

// All mutable state (including the C decoder) is confined to queue. Both
// sources and every request completion run there, in wire order.
final class RPCConnection: @unchecked Sendable {
    private enum Channel { case open, awaitingExit, terminating }
    private static let disconnect = NeovimError.transport("Neovim closed its RPC channel without exiting")

    private struct Pending {
        let method: String
        let quitting: Bool
        let deadline: DispatchTime
        let continuation: CheckedContinuation<Value, Error>
    }

    private let queue = DispatchQueue(label: "picovim.rpc")
    private let collected = DispatchGroup()
    private let child: EmbeddedProcess
    private let timeout: TimeInterval
    private let timer: DispatchSourceTimer
    private let decoder: MessageStream
    private var readers: [ObjectIdentifier: DispatchSourceRead] = [:]
    private var writer: DispatchSourceWrite?
    private var outgoing = Data()
    private var diagnostics = Data()
    private var nextID = 0
    private var pending: [Int: Pending] = [:]
    private var channel = Channel.open
    private var terminal: NeovimError?
    private var grid = LineGrid()
    private var bufferType: Int8?

    let (frames, frameSink) = AsyncThrowingStream<Frame, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let (bufferEvents, bufferSink) = AsyncThrowingStream<BufferEvent, Error>.makeStream(
        bufferingPolicy: .bufferingNewest(32))
    private var workspaceRevision = WorkspaceRevision()
    let (workspaceChanges, workspaceSink) = AsyncStream<WorkspaceRevision>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
    let (titles, titleSink) = AsyncStream<EditorTitle>.makeStream(bufferingPolicy: .bufferingNewest(1))
    // Notifications are not coalesced, so each one reaches the user.
    let (notices, noticeSink) = AsyncStream<EditorNotice>.makeStream(bufferingPolicy: .bufferingNewest(256))

    // Read existing sequence numbers at probe boundaries without instrumenting
    // individual keystrokes or issuing another Neovim request.
    func activity() async -> (requests: Int, workspaceInvalidations: UInt64) {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: (self.nextID, self.workspaceRevision.sequence)) }
        }
    }

    func workspaceIsCurrent(_ revision: WorkspaceRevision) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.terminal == nil && revision == self.workspaceRevision) }
        }
    }

    func invalidateWorkspace(buffersChanged: Bool) {
        queue.async { self.workspaceChanged(buffersChanged: buffersChanged) }
    }

    private func workspaceChanged(buffersChanged: Bool = true) {
        workspaceRevision.advance(buffersChanged: buffersChanged)
        workspaceSink.yield(workspaceRevision)
    }

    static func start(
        executable: URL, arguments: [String] = [], environment: [String: String], directory: URL?,
        timeout: TimeInterval
    ) async throws -> RPCConnection {
        let child = try EmbeddedProcess(
            executable: executable, arguments: arguments, environment: environment, directory: directory)
        let connection = try RPCConnection(child: child, timeout: timeout)
        // Process.run is synchronous. Keep it and its Foundation run loop off
        // the cooperative pool, with no dedicated thread left behind at idle.
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(with: Result { try connection.run() })
            }
        }
        return connection
    }

    /// Attaches to a Neovim already listening at `address`.
    static func connect(address: String, timeout: TimeInterval) async throws -> RPCConnection {
        let child = try await withCheckedThrowingContinuation { continuation in
            // connect(2) blocks; keep it off the cooperative pool.
            Thread.detachNewThread {
                continuation.resume(with: Result { try EmbeddedProcess(connectingTo: address) })
            }
        }
        let connection = try RPCConnection(child: child, timeout: timeout)
        try connection.run()
        return connection
    }

    private init(child: EmbeddedProcess, timeout: TimeInterval) throws {
        self.child = child
        self.timeout = timeout
        decoder = try MessageStream()
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.expireRequests() }
        timer.activate()
    }

    private func run() throws {
        try queue.sync {
            if let process = child.process {
                try runProcess(process)
            }
            for handle in [child.channel, child.diagnostics] {
                let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
                source.setEventHandler { [weak self] in self?.read(handle) }
                source.setCancelHandler { try? handle.close() }
                readers[ObjectIdentifier(handle)] = source
                source.activate()
            }
        }
    }

    private func runProcess(_ process: Process) throws {
        collected.enter()
        do {
            process.terminationHandler = { [weak self, collected] process in
                #if os(Linux)
                    EmbeddedProcess.releaseRunLoop(of: process)
                #endif
                collected.leave()
                guard let self else { return }
                self.queue.async { self.didExit() }
            }
            do {
                try child.run()
            } catch {
                collected.leave()
                throw error
            }
        }
    }

    deinit {
        timer.cancel()
        writer?.cancel()
        for source in readers.values { source.cancel() }
        frameSink.finish()
        bufferSink.finish()
        workspaceSink.finish()
        titleSink.finish()
        noticeSink.finish()
    }

    func attach(_ capabilities: Capabilities, width: Int, height: Int, multigrid: Bool = false) async throws {
        let multigrid = multigrid && capabilities.multigrid
        queue.sync {
            bufferType = capabilities.bufferType
            grid.multigrid = multigrid
        }
        try await call("nvim_set_client_info", [.string("picovim"), .map([:]), .string("ui"), .map([:]), .map([:])])
        try await call(
            "nvim_ui_attach", [.int(width), .int(height), capabilities.attachOptions(multigrid: multigrid)])
    }

    func abort() {
        queue.sync { finish(.closed) }
    }

    // Wait away from the RPC queue so cancellation handlers can close the
    // descriptors and Foundation can finish collecting the process.
    func abortAndCollect(disposable: Bool) async {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async { [self] in
                abort()
                if disposable, collected.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
                    // Only the disposable test/probe path can escalate a
                    // failed :qall!. Never use this on an application close.
                    queue.sync {
                        if let process = child.process, process.isRunning && process.processIdentifier > 1 {
                            _ = kill(process.processIdentifier, SIGKILL)
                        }
                    }
                }
                _ = collected.wait(timeout: .now() + .seconds(2))
                done.resume()
            }
        }
    }

    @discardableResult
    func call(_ method: String, _ arguments: [Value] = [], quitting: Bool = false) async throws -> Value {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if let terminal = self.terminal {
                    if quitting && terminal == .closed {
                        continuation.resume(returning: .null)
                    } else {
                        continuation.resume(throwing: terminal)
                    }
                    return
                }
                self.nextID += 1
                let id = self.nextID
                let deadline = DispatchTime.now() + self.timeout
                // Deadlines increase in request order. One timer covers the
                // oldest outstanding call without retaining a timer per key.
                if self.pending.isEmpty && self.channel == .open { self.timer.schedule(deadline: deadline) }
                self.pending[id] = Pending(
                    method: method, quitting: quitting, deadline: deadline, continuation: continuation)
                do {
                    try self.send(.array([.int(0), .int(id), .string(method), .array(arguments)]))
                } catch {
                    self.fail(error)
                }
            }
        }
    }

    private func expireRequests() {
        guard terminal == nil else { return }
        if channel != .open {
            if !(child.process?.isRunning ?? false) {
                child.process == nil ? finish(nil) : didExit()
            } else if channel == .awaitingExit {
                // Foundation can still report a child as running while it is
                // awaiting collection. Preserve the eventual status and bound
                // cleanup if the disconnected peer ignores termination.
                channel = .terminating
                child.process?.terminate()
                timer.schedule(deadline: .now() + timeout)
            } else {
                finish(Self.disconnect)
            }
            return
        }
        let now = DispatchTime.now()
        for (id, request) in pending where request.deadline <= now {
            pending[id] = nil
            request.continuation.resume(throwing: NeovimError.timeout(request.method))
        }
        if let next = pending.values.map(\.deadline).min() {
            timer.schedule(deadline: next)
        }
    }

    private func send(_ message: Value) throws {
        guard channel == .open else { return }
        outgoing.append(try message.encoded())
        if writer == nil { try drainWrites() }
    }

    private func drainWrites() throws {
        while !outgoing.isEmpty {
            guard let count = try child.writeChunk(outgoing) else {
                awaitExit()
                return
            }
            if count == 0 {
                if writer == nil {
                    let source = DispatchSource.makeWriteSource(
                        fileDescriptor: child.channel.fileDescriptor, queue: queue)
                    source.setEventHandler { [weak self] in
                        do { try self?.drainWrites() } catch { self?.fail(error) }
                    }
                    writer = source
                    source.activate()
                }
                return
            }
            outgoing.removeFirst(count)
        }
        writer?.cancel()
        writer = nil
    }

    // A broken pipe can precede the exit callback. Stop writing, keep
    // draining final responses and diagnostics, and bound the wait even
    // when there was no outstanding RPC to arm the deadline timer.
    private func awaitExit() {
        guard channel == .open else { return }
        // A server closing the connection is the end; there is no exit status.
        if child.process == nil {
            finish(nil)
            return
        }
        channel = .awaitingExit
        writer?.cancel()
        writer = nil
        outgoing.removeAll()
        if pending.isEmpty { timer.schedule(deadline: .now() + timeout) }
    }

    private func read(_ handle: FileHandle, draining: Bool = false) {
        let id = ObjectIdentifier(handle)
        guard terminal == nil, readers[id] != nil else { return }
        do {
            repeat {
                guard let chunk = try child.readChunk(handle) else { return }
                if chunk.isEmpty {
                    readers.removeValue(forKey: id)?.cancel()
                    if handle === child.channel { awaitExit() }
                    return
                }
                if handle === child.channel {
                    try decoder.feed(chunk) { try receive(RPCMessage($0)) }
                } else {
                    diagnostics.append(chunk)
                    diagnostics = diagnostics.suffix(4096)
                }
            } while draining
        } catch {
            fail(error)
        }
    }

    private func receive(_ message: RPCMessage) throws {
        switch message {
        case .response(let id, let error, let result):
            // A response may arrive after the caller's deadline.
            guard let request = pending[id] else { return }
            if error == .null {
                if request.quitting { return }
                request.continuation.resume(returning: result)
            } else {
                let fields = try error.elements(2)
                let failure = try NeovimError.rpc(
                    method: request.method, code: fields[0].number, message: fields[1].text)
                request.continuation.resume(throwing: failure)
            }
            pending[id] = nil
        case .request(let id, let method, _):
            // A blocking rpcrequest from a plugin must receive a reply.
            try send(.array([.int(1), .int(id), .string("Unsupported client method: \(method)"), .null]))
        case .notification(let method, let arguments):
            switch method {
            case "redraw":
                let order = grid.tabOrder
                try grid.apply(arguments) { frameSink.yield($0) }
                if grid.tabOrder != order { workspaceChanged() }
            case "picovim_title":
                // A malformed hint is ignored. It never affects editing.
                if let title = EditorTitle(arguments) { titleSink.yield(title) }
            case "picovim_notify", "picovim_progress", "picovim_problems", "picovim_debug", "picovim_select",
                "picovim_input", "picovim_outline", "picovim_scroll", "picovim_markdown", "picovim_line",
                "picovim_picker", "picovim_extui", "picovim_folds", "picovim_folders", "picovim_whichkey",
                "picovim_lightbulb", "picovim_completion", "picovim_zen", "picovim_open",
                "picovim_scope", "picovim_indent", "picovim_yank",
                "picovim_colors", "picovim_statusbars",
                "picovim_callouts", "picovim_minimap", "picovim_terminals":
                if let notice = EditorNotice(method: method, arguments: arguments) { noticeSink.yield(notice) }
            case "picovim_workspace_changed":
                workspaceChanged(buffersChanged: arguments.first != .bool(false))
            case "nvim_buf_lines_event", "nvim_buf_changedtick_event", "nvim_buf_detach_event":
                if let bufferType, let event = try BufferEvent(method: method, arguments: arguments, type: bufferType) {
                    bufferSink.yield(event)
                }
            default:
                break
            }
        }
    }

    private func didExit() {
        guard terminal == nil else { return }
        // A process termination callback can race the final readability event.
        for handle in [child.channel, child.diagnostics] {
            read(handle, draining: true)
        }
        guard let process = child.process else { return }
        let status = process.terminationStatus
        let signaled = process.terminationReason == .uncaughtSignal
        if channel == .terminating && signaled && status == SIGTERM {
            finish(Self.disconnect)
        } else if status != 0 || signaled {
            finish(.exited(status: status, signaled: signaled, stderr: String(decoding: diagnostics, as: UTF8.self)))
        } else {
            do {
                try decoder.finish()
                finish(nil)
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        finish(error as? NeovimError ?? .transport(String(describing: error)))
    }

    private func finish(_ error: NeovimError?) {
        guard terminal == nil else { return }
        terminal = error ?? .closed
        timer.cancel()
        writer?.cancel()
        for source in readers.values { source.cancel() }
        outgoing.removeAll()
        for request in pending.values {
            if request.quitting && error == nil {
                request.continuation.resume(returning: .null)
            } else {
                request.continuation.resume(throwing: error ?? NeovimError.closed)
            }
        }
        pending.removeAll()
        frameSink.finish(throwing: error)
        bufferSink.finish(throwing: error)
        workspaceSink.finish()
        titleSink.finish()
        noticeSink.finish()
        if channel != .terminating, let process = child.process, process.isRunning { process.terminate() }
    }
}
