import Foundation
import IsolatedNeovim
import PicoVimCore

do {
    try await withProfile(
        config: """
            vim.keymap.set('n', '<F6>', 'iPicoVim via init.lua<Esc>')
            """
    ) { profile in
        let start = ContinuousClock.now
        let editor = try await profile.launch()
        do {
            let initial = try await nextMatch(in: editor.frames, "first flush")
            let ready = ContinuousClock.now
            try await editor.input("<F6>")
            let edited = try await nextMatch(in: editor.frames, "mapped input") { frame in
                frame.rows[0].map(\.text).joined().hasPrefix("PicoVim via init.lua")
            }
            let displayed = ContinuousClock.now
            let state = try await editor.state()
            guard let cursor = edited.cursor else { throw NeovimError.malformed("missing cursor") }
            let api = editor.capabilities
            print("Neovim \(api.version) · API \(api.apiLevel) · channel \(api.channel) · ext_linegrid")
            print(
                "\(initial.width)×\(initial.height) · frame \(edited.sequence) · cursor (\(cursor.row), \(cursor.column))"
            )
            print(
                "\(state.listedBuffers.count) listed buffer(s) · \(state.tabpages.flatMap(\.windows).count) window(s) · \(state.tabpages.count) tabpage(s)"
            )
            print(edited.rows[0].map(\.text).joined().trimmingCharacters(in: .whitespaces))
            print(
                "Launch to first flush \(start.duration(to: ready)) · key to matching flush \(ready.duration(to: displayed))"
            )
            try await editor.shutdown(discardChanges: true)
        } catch {
            try? await editor.shutdown(discardChanges: true)
            throw error
        }
    }
    print("Neovim exited cleanly.")
} catch {
    FileHandle.standardError.write(Data("picovim-probe: \(error)\n".utf8))
    exit(1)
}
