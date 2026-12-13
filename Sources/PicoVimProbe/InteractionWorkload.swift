import Foundation
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation

private struct InteractionSample: Encodable {
    let buffers: Int
    let nativeTabs: Bool
    let keys: Int
    let keyToScreen: Timing
    let requests: Int
    let invalidations: UInt64
    let switches: Int
    let switchToProjection: Timing?
    let switchRequests: Int
    let prepareProjection: Timing?
}

/// Use the app's actual input queue, frame consumer and optional observer.
/// Only an arrival signal is queued. The sample checks the latest complete state.
@MainActor
private final class Interaction {
    let window = WindowSession(size: GridSize(columns: 80, rows: 24))
    private let (changes, signal) = AsyncThrowingStream<Void, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var frame: Frame?
    private var workspace: WorkspaceProjection?

    private func until(_ ready: () -> Bool) async throws {
        if ready() { return }
        for try await _ in changes where ready() { return }
        throw NeovimError.closed
    }

    private func send(_ keys: String) throws {
        guard window.input(keys) else { throw NeovimError.transport("input refused during interaction sample") }
    }

    func run(_ editor: NeovimSession, buffers: Int, native: Bool) async throws -> InteractionSample {
        window.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .display(let screen):
                self.frame = screen.frame
                self.signal.yield(())
            case .finished(let error): self.signal.finish(throwing: error)
            case .operationFailed(let error), .closeRefused(let error): self.signal.finish(throwing: error)
            case .closeRequiresInput: self.signal.finish(throwing: NeovimError.transport("unexpected prompt"))
            }
        }
        if native {
            window.onWorkspace = { [weak self] snapshot in
                self?.workspace = snapshot
                self?.signal.yield(())
            }
        }
        window.start { _ in editor }
        try await until {
            guard let frame, let cursor = frame.cursor else { return false }
            return frame.rows[cursor.row][0].text == "P" && frame.mode == "normal"
                && (!native || (workspace?.files.count == buffers && frame.externalTabline))
        }
        try send("A!")
        try await until {
            frame?.mode == "insert" && frame?.cursor?.column == 5
                && (!native || workspace?.tabs.first?.modified == true)
        }

        // Alternate two distinct cursor positions in an already dirty buffer.
        // Neither a repeated frame nor an unrelated workspace event counts.
        var keys: [Double] = []
        let before = await editor.activity()
        for index in 0..<2000 {
            let inserting = index.isMultiple(of: 2)
            let start = ContinuousClock.now
            try send(inserting ? KeyRoute.literal("x") : "<BS>")
            try await until {
                guard let frame, let cursor = frame.cursor else { return false }
                return cursor.column == (inserting ? 6 : 5) && frame.rows[cursor.row][5].text == (inserting ? "x" : " ")
            }
            keys.append(milliseconds(start, .now))
        }
        let after = await editor.activity()
        try send("<Esc>")
        try await until { frame?.mode == "normal" }
        var switches: [Double] = []
        var labels: [Double] = []
        let navigation = await editor.activity()
        if native {
            guard let initial = workspace, initial.tabs.count == 2 else {
                throw NeovimError.malformed("missing workspaces")
            }
            for i in 0..<100 {
                let expected = initial.tabs[(i + 1) % 2].id
                let start = ContinuousClock.now
                try send("gt")
                try await until { workspace?.active.id == expected }
                switches.append(milliseconds(start, .now))
            }
            for _ in 0..<100 {
                let start = ContinuousClock.now
                guard let model = WorkspaceProjection(initial.state), model.fileIndex.count == buffers else {
                    throw NeovimError.malformed("listed buffer count changed")
                }
                labels.append(milliseconds(start, .now))
            }
        }
        let end = await editor.activity()
        return InteractionSample(
            buffers: buffers, nativeTabs: native, keys: keys.count, keyToScreen: Timing(keys),
            requests: after.requests - before.requests,
            invalidations: after.workspaceInvalidations - before.workspaceInvalidations,
            switches: switches.count, switchToProjection: native ? Timing(switches) : nil,
            switchRequests: end.requests - navigation.requests, prepareProjection: native ? Timing(labels) : nil)
    }
}

func measureInteraction(checkpoints: Bool) async throws {
    for count in [10, 100, 1000] {
        let config = """
            vim.o.swapfile = false
            vim.o.hidden = true
            vim.api.nvim_create_autocmd('VimEnter', {once = true, callback = function()
              vim.cmd('file first.lua')
              vim.cmd('tabnew second.lua')
              vim.cmd('tabfirst')
              for i = 3, \(count) do vim.cmd('badd dir' .. i .. '/same.lua') end
              vim.api.nvim_buf_set_lines(0,0,-1,false,{'Pico'})
              vim.bo.modified = false
            end})
            """
        for native in [false, true] {
            try await withEditor(config: config) { editor in
                let interaction = await Interaction()
                defer { withExtendedLifetime(interaction) {} }
                let sample = try await withTimeout(.seconds(90), "input and tab sample") {
                    try await interaction.run(editor, buffers: count, native: native)
                }
                FileHandle.standardOutput.write(try JSONEncoder().encode(sample) + Data([10]))
                if checkpoints { _ = readLine() }
            }
        }
    }
}
