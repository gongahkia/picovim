import PicoVimCore

/// Only viewport changes feed this queue. A grid_resize redraw is output,
/// so Neovim clamping a request cannot trigger another resize.
package struct ResizeQueue {
    private var applied: GridSize?
    private var sending: GridSize?
    package var latest: GridSize

    package init(initial: GridSize) {
        applied = initial
        latest = initial
    }

    package mutating func begin() -> GridSize? {
        guard sending == nil, latest != applied else { return nil }
        sending = latest
        return latest
    }

    package mutating func complete(success: Bool) {
        // A timed-out request may still have changed Neovim's grid. The
        // previously acknowledged size is no longer safe to deduplicate.
        applied = success ? sending : nil
        sending = nil
    }
}

/// One window, one child and one consumer. UI callbacks run synchronously on
/// the main actor. The only backlog of flushed frames lives in NeovimSession.
@MainActor
package final class WindowSession {
    package enum Phase { case idle, starting, running, closing, finished }
    package enum Event: Sendable {
        case display(Screen)
        case operationFailed(Error)
        case closeRefused(Error)
        case finished(Error?)
    }

    package private(set) var phase: Phase = .idle
    package var onEvent: (Event) -> Void = { _ in }
    private var editor: NeovimSession?
    private var screen: Screen?
    private var sizes: ResizeQueue
    private var keys = ""
    private var pendingFocus: Bool?
    private var reader: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var inputTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?

    package init(size: GridSize) {
        sizes = ResizeQueue(initial: size)
    }

    deinit {
        reader?.cancel()
        resizeTask?.cancel()
        inputTask?.cancel()
        closeTask?.cancel()
    }

    package func start(launch: @escaping @Sendable (GridSize) async throws -> NeovimSession) {
        guard phase == .idle else { return }
        phase = .starting
        let initial = sizes.latest
        sizes = ResizeQueue(initial: initial)
        reader = Task { [weak self] in
            do {
                let editor = try await launch(initial)
                guard self != nil else {
                    try await editor.shutdown()
                    return
                }
                self?.attached(editor)
                for try await frame in editor.frames {
                    guard let self, !Task.isCancelled else { return }
                    if let next = Screen(frame, replacing: self.screen) {
                        self.screen = next
                        self.onEvent(.display(next))
                    }
                }
                self?.finish(nil)
            } catch {
                self?.finish(error)
            }
        }
    }

    private func attached(_ editor: NeovimSession) {
        self.editor = editor
        if phase == .closing {
            beginShutdown()
        } else {
            phase = .running
            sendResizeIfNeeded()
            drainInput()
        }
    }

    package func resize(to size: GridSize) {
        sizes.latest = size
        sendResizeIfNeeded()
    }

    private func sendResizeIfNeeded() {
        guard phase == .running, let editor, let size = sizes.begin() else { return }
        resizeTask = Task { [weak self] in
            do {
                try await editor.resize(width: size.columns, height: size.rows)
                self?.resizeCompleted(size, error: nil)
            } catch {
                self?.resizeCompleted(size, error: error)
            }
        }
    }

    private func resizeCompleted(_ size: GridSize, error: Error?) {
        resizeTask = nil
        sizes.complete(success: error == nil)
        guard phase == .running else { return }
        if let error, sizes.latest == size {
            onEvent(.operationFailed(error))
            return
        }
        sendResizeIfNeeded()
    }

    /// Minimal ordered prompt input. Bound pending keys even if the child stalls.
    @discardableResult
    package func input(_ notation: String) -> Bool {
        guard phase == .running, notation.utf8.count <= 4096 - keys.utf8.count else { return false }
        keys.append(notation)
        drainInput()
        return true
    }

    package func focus(_ focused: Bool) {
        pendingFocus = focused
        drainInput()
    }

    private func drainInput() {
        guard phase == .running, let editor, inputTask == nil, !keys.isEmpty || pendingFocus != nil else { return }
        inputTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                do {
                    if let focused = self.pendingFocus {
                        self.pendingFocus = nil
                        try await editor.setFocus(focused)
                    } else if let pending = self.takeKeys() {
                        try await editor.input(pending)
                    } else {
                        break
                    }
                } catch {
                    if self.phase == .running { self.onEvent(.operationFailed(error)) }
                }
            }
            self?.inputTask = nil
        }
    }

    private func takeKeys() -> String? {
        guard !keys.isEmpty, phase != .finished else { return nil }
        defer { keys = "" }
        return keys
    }

    package func close() {
        switch phase {
        case .idle: finish(nil)
        case .starting, .running:
            // Do not abandon a launch. If attachment succeeds, it owns a
            // potentially modified session and must follow the normal quit path.
            phase = .closing
            beginShutdown()
        case .closing, .finished: break
        }
    }

    private func beginShutdown() {
        guard let editor else { return }
        let lastInput = inputTask
        closeTask = Task { [weak self] in
            await lastInput?.value
            do {
                try await editor.shutdown()
                self?.finish(nil)
            } catch {
                guard let self, self.phase == .closing else { return }
                self.closeTask = nil
                if case NeovimError.exited = error {
                    self.finish(error)
                } else {
                    self.phase = .running
                    self.sendResizeIfNeeded()
                    self.drainInput()
                    self.onEvent(.closeRefused(error))
                }
            }
        }
    }

    private func finish(_ error: Error?) {
        guard phase != .finished else { return }
        phase = .finished
        reader?.cancel()
        resizeTask?.cancel()
        inputTask?.cancel()
        closeTask?.cancel()
        editor = nil
        screen = nil
        keys = ""
        onEvent(.finished(error))
    }
}
