import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

func withSmoke(_ body: (NeovimSession) async throws -> Void) async throws {
    let profile = try Profile.smoke()
    defer { withExtendedLifetime(profile) {} }
    let editor = try await profile.launch(width: 112, height: 32)
    do {
        _ = try await nextMatch(in: editor.frames, "interactive profile") { frame in
            frame.rows.contains { $0.map(\.text).joined().contains("PicoVim input") }
        }
        try await body(editor)
        try await editor.shutdown(discardChanges: true)
    } catch {
        try? await editor.shutdown(discardChanges: true)
        throw error
    }
}

extension Frame {
    func contains(_ substring: String) -> Bool {
        rows.contains { $0.map(\.text).joined().contains(substring) }
    }
}

struct ConfigurationTests {
    @Test func profileRunsUserMappingsAutocommandsCommandsAndThemeChanges() async throws {
        try await withSmoke { editor in
            let visits = try await editor.lua("return vim.g.smoke_visits").number
            let initial = try await editor.state()
            #expect(initial.tabpages.count == 2)
            #expect(initial.tabpages[0].windows.count == 2)
            #expect(initial.listedBuffers.count == 3)
            try await editor.input("A" + KeyRoute.literal(" λ<Esc>") + "jk")
            let edit = try await nextMatch(in: editor.frames, "insert mapping") {
                $0.mode == "normal" && $0.contains("PicoVim input λ<Esc>") && $0.contains("SMOKE")
            }
            try await editor.input(" t")
            _ = try await nextMatch(in: editor.frames, "leader theme") { $0.highlights[0] != edit.highlights[0] }
            try await editor.input("<C-w>l")
            #expect(try await editor.state().tabpages[0].currentWindow != initial.tabpages[0].currentWindow)
            try await editor.input("gt")
            #expect(try await editor.state().currentTabpage == initial.tabpages[1].id)
            try await editor.input("gt<C-n>")
            #expect(try await editor.lua("return vim.g.smoke_visits").number > visits)
            #expect(try await editor.state().tabpages[0].windows != initial.tabpages[0].windows)
            try await editor.command("SmokeHorizontal")
            #expect(try await editor.state().tabpages[0].windows.count == 3)
            await #expect(throws: NeovimError.self) { try await editor.shutdown() }
            #expect(try await editor.state().buffers.contains { $0.modified })
        }
    }

    @Test func pluginStyleOverlaysAndChromeRemainNeovimComposed() async throws {
        try await withSmoke { editor in
            try await editor.input("<C-p>")
            _ = try await nextMatch(in: editor.frames, "popup") { $0.contains("PicoVim popover") }
            #expect(try await editor.state().tabpages[0].windows.count == 3)
            try await editor.input(" fg")
            _ = try await nextMatch(in: editor.frames, "closed popup") { !$0.contains("PicoVim popover") }
            try await editor.command("SmokeTabline")
            try await editor.command("SmokeBar")
            _ = try await nextMatch(in: editor.frames, "custom UI") {
                $0.contains("CUSTOM TABS") && $0.contains("Custom breadcrumb") && $0.contains("SMOKE")
            }
            let extensions = try await editor.lua(
                """
                local ui = vim.api.nvim_list_uis()[1]
                return ui.ext_multigrid or ui.ext_tabline or ui.ext_popupmenu or ui.ext_cmdline or ui.ext_messages or false
                """)
            #expect(extensions == .bool(false))
        }
    }

    @Test func terminalChordStartsInteractiveTerminal() async throws {
        try await withSmoke { editor in
            let chord = KeyStroke(.character, text: "\\", modifiers: .control)
            guard case .notation(let keys) = chord.route() else {
                Issue.record("terminal chord")
                return
            }
            try await editor.input(keys)
            _ = try await nextMatch(in: editor.frames, "terminal buffer") { $0.contains("term://") }
            #expect(try await editor.lua("return vim.fn.mode()") == .string("t"))
            try await editor.input("sentinel<CR>")
            _ = try await nextMatch(in: editor.frames, "echo") { $0.contains("sentinel") }
            try await editor.input("<C-\\><C-n>")
        }
    }
}
