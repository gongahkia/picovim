import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

func nextWorkspace(
    _ editor: NeovimSession, _ description: String,
    reusing previous: WorkspaceProjection? = nil,
    _ matches: @Sendable @escaping (WorkspaceProjection) -> Bool = { _ in true }
)
    async throws -> (WorkspaceRevision, WorkspaceProjection)
{
    try await withTimeout(.seconds(5), description) {
        for await revision in editor.workspaceChanges {
            if let projection = try await WorkspaceProjection.read(editor, at: revision, reusing: previous),
                matches(projection)
            {
                return (revision, projection)
            }
        }
        throw NeovimError.closed
    }
}

@Suite(.serialized)
struct WorkspaceTests {
    @Test func navigationSkipsHiddenBufferLookupsButKeepsCoalescedMetadataChanges() async throws {
        try await withSmoke { editor in
            try await editor.command("badd hidden.lua")
            try await editor.watchWorkspace()
            let (_, first) = try await nextWorkspace(editor, "initial files")
            let hidden = try #require(first.files.first { $0.name.hasSuffix("hidden.lua") })
            _ = try await editor.lua(
                """
                local lookup = vim.api.nvim_buf_get_name
                vim.g.hidden_lookups = 0
                vim.api.nvim_buf_get_name = function(b)
                  if b == \(hidden.id.rawValue) then vim.g.hidden_lookups = vim.g.hidden_lookups + 1 end
                  return lookup(b)
                end
                """)
            try await editor.input("gt")
            let (_, second) = try await nextWorkspace(editor, "switch without enumeration", reusing: first) {
                $0.active.id != first.active.id
            }
            let lookups = try await editor.lua("return vim.g.hidden_lookups")
            #expect(lookups == .int(0))
            #expect(second.state == (try await editor.state()))

            // Skip a known metadata update. The next layout notification must
            // still reject the old file list even if membership is unchanged.
            try await editor.command("setlocal readonly")
            _ = try await nextWorkspace(editor, "readonly notification", reusing: second) {
                $0.files.contains { $0.name.hasSuffix("notes.txt") && $0.readOnly }
            }
            try await editor.input("gt")
            let (_, third) = try await nextWorkspace(editor, "option then switch", reusing: second) {
                $0.active.id == first.active.id
            }
            #expect(third.files.contains { $0.name.hasSuffix("notes.txt") && $0.readOnly })
            #expect(third.state == (try await editor.state()))

            try await editor.command("file after.lua")
            _ = try await nextMatch(in: editor.frames, "renamed file") { $0.contains("after.lua") }
            try await editor.perform(.select(second.active.id))
            let (_, renamed) = try await nextWorkspace(editor, "rename then select", reusing: third) {
                $0.active.id == second.active.id
            }
            #expect(renamed.files.contains { $0.name.hasSuffix("after.lua") })
            #expect(renamed.state == (try await editor.state()))
        }
    }

    @Test func layoutQueryDetectsUnannouncedBufferMembershipChanges() async throws {
        try await withSmoke { editor in
            try await editor.watchWorkspace()
            let (_, first) = try await nextWorkspace(editor, "initial files")
            try await editor.command("noautocmd badd silent.lua")
            try await editor.perform(.select(first.tabs[1].id))
            let (_, switched) = try await nextWorkspace(editor, "native switch", reusing: first) {
                $0.active.id != first.active.id
            }
            #expect(switched.files.contains { $0.name.hasSuffix("silent.lua") })
            #expect(switched.state == (try await editor.state()))
        }
    }

    @Test func nativeTabOrderFollowsPluginMoveWithoutCommandLineOrAutocmd() async throws {
        try await withSmoke { editor in
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 108, height: 30)
            _ = try await nextMatch(in: editor.frames, "native tabline") { $0.externalTabline && $0.height == 30 }
            try await editor.watchWorkspace()
            let (_, original) = try await nextWorkspace(editor, "initial tab order")
            try await editor.command("noautocmd tabmove $")
            let (_, reordered) = try await nextWorkspace(editor, "plugin tab order") {
                $0.tabs.last?.id == original.active.id
            }
            #expect(reordered.active == original.active)
            #expect(reordered.tabs.map(\.id) == original.tabs.reversed().map(\.id))
        }
    }

    @Test func draggedWorkspacesAndFilesTakeTheirNewPlaces() async throws {
        try await withSmoke { editor in
            try await editor.command("tabnew | tabnew | badd one.txt | badd two.txt")
            func tabs() async throws -> [TabpageID] { try await editor.state().tabpages.map(\.id) }
            let original = try await tabs()
            try #require(original.count >= 4)
            // Every target, rightward and leftward, ends where it was dropped.
            for (tab, target) in [(0, 2), (3, 0), (1, 3), (2, 1), (0, 0), (1, 99)] {
                let before = try await tabs()
                try await editor.perform(.reorder(before[tab], to: target))
                var expected = before
                let moved = expected.remove(at: tab)
                expected.insert(moved, at: min(target, expected.count))
                #expect(try await tabs() == expected, "tab \(tab) to \(target)")
                #expect(try await editor.state().currentTabpage == moved)
            }

            // Files keep a PicoVim order that every strip reads.
            let state = try await editor.state()
            let files = try #require(WorkspaceProjection(state)).files.map(\.id)
            try #require(files.count >= 3)
            #expect(state.fileOrder.isEmpty)
            try await editor.perform(.reorderFile(files.last!, to: 0))
            var model = try #require(WorkspaceProjection(try await editor.state()))
            #expect(model.files.map(\.id) == [files.last!] + files.dropLast())
            #expect(model.fileIndex[files.last!] == 0)
            try await editor.perform(.reorderFile(files.last!, to: 2))
            model = try #require(WorkspaceProjection(try await editor.state()))
            var expected = Array(files.dropLast())
            expected.insert(files.last!, at: 2)
            #expect(model.files.map(\.id) == expected)
            // A new file joins at the end; a deleted one simply drops out.
            try await editor.command("badd three.txt")
            try await editor.command("bdelete \(expected[0].rawValue)")
            model = try #require(WorkspaceProjection(try await editor.state()))
            #expect(Array(model.files.map(\.id).dropLast()) == Array(expected.dropFirst()))
            #expect(model.files.last.map { $0.name.hasSuffix("three.txt") } == true)
            await #expect(throws: (any Error).self) {
                try await editor.perform(.reorderFile(expected[0], to: 0))
            }
        }
    }

    @Test func droppedFilesOpenInTheSplitTheyLandOn() async throws {
        try await withSmoke { editor in
            // Neovim names buffers by the real path (/private/var, not /var).
            let temporary = FileManager.default.temporaryDirectory.path
            let real = realpath(temporary, nil).map { pointer in
                defer { free(pointer) }
                return String(cString: pointer)
            }
            let folder = URL(fileURLWithPath: real ?? temporary).appendingPathComponent("picovim-drop-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // Names Ex would otherwise expand or split.
            let names = ["one.txt", "two %#.txt", "three [x] $HOME.txt"]
            let paths = names.map { folder.appendingPathComponent($0).path }
            for (name, path) in zip(names, paths) {
                try "\(name)\n".write(toFile: path, atomically: true, encoding: .utf8)
            }
            let before = try await editor.state()
            let windows = try #require(before.tabpages.first { $0.id == before.currentTabpage }).windows
            try #require(windows.count >= 2)
            let target = windows.first {
                $0.id != before.tabpages.first { $0.id == before.currentTabpage }?.currentWindow
            }!

            try await editor.perform(.drop(paths, in: target.id, split: false))
            var state = try await editor.state()
            var tab = try #require(state.tabpages.first { $0.id == state.currentTabpage })
            #expect(tab.currentWindow == target.id && tab.windows.count == windows.count)
            let shown = try #require(state.buffers.first { $0.id == tab.windows.first { $0.id == target.id }?.buffer })
            #expect(shown.name == paths[2])
            for path in paths { #expect(state.listedBuffers.contains { $0.name == path }) }
            #expect(try await editor.lua("return vim.fn.getline(1)") == .string(names[2]))

            // Option-drop: a new split beside the one under the pointer.
            try await editor.perform(.drop([paths[0]], in: target.id, split: true))
            state = try await editor.state()
            tab = try #require(state.tabpages.first { $0.id == state.currentTabpage })
            #expect(tab.windows.count == windows.count + 1)
            #expect(
                state.buffers.first { $0.id == tab.windows.first { $0.id == tab.currentWindow }?.buffer }?.name
                    == paths[0])

            await #expect(throws: (any Error).self) {
                try await editor.perform(.drop(["relative.txt"], in: nil, split: false))
            }
        }
    }

    @Test func tablineCanBeExternalizedAfterStartupAndRestoredWithoutOptionWrites() async throws {
        try await withSmoke { editor in
            let original = try await editor.lua("return {vim.o.tabline,vim.o.showtabline,vim.o.winbar}")
            try await editor.setNativeTabline(true)
            // Only an actual change in viewport dimensions relays out the tab row.
            try await editor.resize(width: 112, height: 30)
            _ = try await nextMatch(in: editor.frames, "external tabline") { $0.externalTabline && $0.height == 30 }
            #expect(try await editor.lua("return {vim.o.tabline,vim.o.showtabline,vim.o.winbar}") == original)
            #expect(try await editor.state().tabpages[0].windows[0].row == 0)
            try await editor.command("SmokeTabline")
            #expect(try await editor.state().customTabline)
            try await editor.setNativeTabline(false)
            try await editor.resize(width: 112, height: 32)
            _ = try await nextMatch(in: editor.frames, "restored plugin tabline") {
                !$0.externalTabline && $0.contains("CUSTOM TABS")
            }
            #expect(try await editor.state().tabpages[0].windows[0].row == 1)
        }
    }

    @Test func keyboardChangesInvalidateByHandleAndSupersedeStaleQueries() async throws {
        try await withSmoke { editor in
            try await editor.watchWorkspace()
            let (rev, original) = try await nextWorkspace(editor, "initial state")
            let other = original.tabs[1].id
            try await editor.input("gt")
            let (_, switched) = try await nextWorkspace(editor, "keyboard tab") { $0.active.id == other }
            #expect(try await WorkspaceProjection.read(editor, at: rev, reusing: original) == nil)
            #expect(switched.state.tabpages[0].windows == original.active.windows)
            try await editor.input(":tabmove 0<CR>")
            _ = try await nextWorkspace(editor, "keyboard order") { $0.tabs.first?.id == other }
            try await editor.input("gt<C-w>l")
            let (_, focused) = try await nextWorkspace(editor, "keyboard focus") {
                $0.active.id == original.active.id && $0.active.currentWindow != original.active.currentWindow
            }
            try await editor.input("<C-n>")
            _ = try await nextWorkspace(editor, "mapped buffer switch") {
                $0.active.windows.map(\.buffer) != focused.active.windows.map(\.buffer)
            }
            try await editor.input("iwork<Esc>")
            _ = try await nextWorkspace(editor, "modified indicators") { $0.tabs.contains { $0.modified } }
            try await editor.input(":setlocal readonly<CR>:file renamed.lua<CR>")
            _ = try await nextWorkspace(editor, "rename and readonly") {
                $0.files.contains { $0.name.hasSuffix("renamed.lua") && $0.readOnly && $0.modified }
            }
        }
    }

    @Test func fileLabelsCoverHiddenUnnamedSpecialAndDuplicateBuffers() async throws {
        try await withSmoke { editor in
            _ = try await editor.lua(
                """
                local api = vim.api
                api.nvim_create_buf(true,false)
                api.nvim_create_buf(true,false)
                local b = api.nvim_create_buf(true,true)
                api.nvim_buf_set_name(b,'Special')
                api.nvim_create_buf(false,true)
                vim.cmd('badd another/left/input.lua')
                """)
            let model = try #require(WorkspaceProjection(try await editor.state()))
            #expect(model.files.count == 7)
            #expect(model.files.filter { $0.name == "" }.count == 2)
            #expect(Set(model.files.map { model.title(for: $0.id) }).count == 7)
            #expect(model.files.contains { !$0.loaded && $0.name.contains("another") })
            let special = try #require(model.files.first { $0.kind == "nofile" })
            #expect(model.closeRestriction(special, in: model.active.currentWindow) != nil)
            await #expect(throws: NeovimError.self) {
                try await editor.perform(.closeFile(special.id, in: model.active.currentWindow))
            }
            try await editor.command("SmokeTerminal")
            let terminal = try #require(WorkspaceProjection(try await editor.state()))
            let term = try #require(terminal.files.first { $0.kind == "terminal" })
            #expect(terminal.title(for: term.id).contains("Terminal"))
            #expect(terminal.closeRestriction(term, in: model.active.currentWindow) != nil)
        }
    }

    @Test func projectionReuseRefreshesLabelsAndVisibilityWhenTheirInputsChange() async throws {
        try await withSmoke { editor in
            let first = try #require(WorkspaceProjection(try await editor.state()))
            let left = first.active.windows[0]
            let right = first.active.windows[1]
            let file = try #require(first.files.first { $0.id == left.buffer })
            #expect(first.closeRestriction(file, in: left.id) == nil)
            try await editor.perform(.show(left.buffer, in: right.id))
            let shared = try #require(WorkspaceProjection(try await editor.state(), reusing: first))
            #expect(shared.fileIndex == first.fileIndex)
            #expect(shared.closeRestriction(file, in: left.id) != nil)
            try await editor.command("file unique.lua")
            let renamed = try #require(WorkspaceProjection(try await editor.state(), reusing: shared))
            #expect(renamed.title(for: left.buffer) == "unique.lua")
            #expect(renamed.title(for: right.buffer) == "input.lua")
            try await editor.command("setlocal nobuflisted")
            let hidden = try #require(WorkspaceProjection(try await editor.state(), reusing: renamed))
            #expect(hidden.fileIndex[left.buffer] == nil)
            #expect(hidden.fileIndex[right.buffer] != nil)
        }
    }

    @Test func nativeSelectionSharesEditsAndTargetsOnlyTheRequestedSplit() async throws {
        try await withSmoke { editor in
            let before = try await editor.state()
            let windows = before.tabpages[0].windows
            let target = windows[1]
            try await editor.perform(.show(windows[0].buffer, in: target.id))
            let shared = try await editor.state()
            #expect(shared.tabpages[0].currentWindow == target.id)
            #expect(shared.tabpages[0].windows.map(\.buffer) == [windows[0].buffer, windows[0].buffer])
            await #expect(throws: NeovimError.self) {
                try await editor.perform(.closeFile(windows[0].buffer, in: target.id))
            }
            try await editor.input("gg0iShared <Esc>")
            _ = try await nextMatch(in: editor.frames, "shared redraw") { frame in
                let row = frame.rows[windows[0].row]
                return windows.allSatisfy { row.dropFirst($0.column).prefix(7).map(\.text).joined() == "Shared " }
            }
            try await editor.perform(.show(target.buffer, in: target.id))
            #expect(try await editor.state().tabpages[0].windows == windows)
            await #expect(throws: NeovimError.self) {
                try await editor.perform(.closeFile(windows[0].buffer, in: windows[0].id))
            }
            #expect(try await editor.lines(in: windows[0].buffer, from: 0, to: 1).first?.hasPrefix("Shared") == true)
        }
    }

    @Test(arguments: ["unload", "delete", "wipe"])
    func nativeSwitchRefusesToDiscardABufferOnHide(_ policy: String) async throws {
        try await withSmoke { editor in
            let state = try await editor.state()
            let left = state.tabpages[0].windows[0]
            let right = state.tabpages[0].windows[1]
            let path = try #require(state.buffers.first { $0.id == right.buffer }?.name)
            try await editor.command("setlocal bufhidden=\(policy)")
            try await editor.input("A UNSAVED<Esc>")
            _ = try await nextMatch(in: editor.frames, "modified outgoing file") { $0.contains("UNSAVED") }
            await #expect(throws: NeovimError.self) {
                try await editor.perform(.show(right.buffer, in: left.id))
            }
            await #expect(throws: NeovimError.self) { try await editor.edit(.new) }
            await #expect(throws: NeovimError.self) { try await editor.edit(.open(path)) }
            #expect(try await editor.state().tabpages[0].windows[0].buffer == left.buffer)
            #expect(try await editor.lines(in: left.buffer, from: 0, to: 1).first?.hasSuffix("UNSAVED") == true)
        }
    }

    @Test func workspaceCommandsRetainLayoutsAndRejectStaleOrUnsafeHandles() async throws {
        try await withSmoke { editor in
            let initial = try await editor.state()
            let original = initial.currentTabpage
            let notes = initial.tabpages[1].id
            try await editor.perform(.move(notes, left: true))
            #expect(try await editor.state().tabpages.first?.id == notes)
            try await editor.perform(.move(notes, left: false))
            #expect(try await editor.state().tabpages.last?.id == notes)
            try await editor.perform(.create)
            let created = try await editor.state().currentTabpage
            try await editor.perform(.close(created))
            await #expect(throws: NeovimError.self) { try await editor.perform(.select(created)) }
            try await editor.perform(.select(original))
            #expect(try await editor.state().tabpages[0].windows == initial.tabpages[0].windows)
            try await editor.input("iunsaved<Esc>")
            await #expect(throws: NeovimError.self) { try await editor.perform(.close(original)) }
            try await editor.perform(.close(notes))
            #expect(try await editor.state().tabpages.count == 1)
            await #expect(throws: NeovimError.self) { try await editor.perform(.close(original)) }
        }
    }

    @Test func fileCloseProtectsOtherTabpagesAndFloatsThenPreservesBothSplits() async throws {
        try await withSmoke { editor in
            let initial = try await editor.state()
            let first = initial.tabpages[0].windows[0]
            let notes = initial.tabpages[1].windows[0]
            await #expect(throws: NeovimError.self) { try await editor.perform(.closeFile(notes.buffer, in: first.id)) }
            try await editor.command("tab split")
            await #expect(throws: NeovimError.self) { try await editor.perform(.show(first.buffer, in: first.id)) }
            try await editor.command("tabclose")
            // 'tabclose' may focus the following workspace, which contains notes.
            try await editor.perform(.select(initial.currentTabpage))
            #expect(try await editor.state().tabpages[0].currentWindow == first.id)
            _ = try await editor.lua(
                """
                vim.g.w=vim.api.nvim_open_win(0,false,{relative='editor',row=4,col=3,width=10,height=2})
                """)
            await #expect(throws: NeovimError.self) { try await editor.perform(.closeFile(first.buffer, in: first.id)) }
            _ = try await editor.lua("vim.api.nvim_win_close(vim.g.w,false)")
            try await editor.perform(.closeFile(first.buffer, in: first.id))
            let after = try await editor.state()
            #expect(!after.buffers.contains { $0.id == first.buffer })
            #expect(after.tabpages[0].windows.map(\.id) == initial.tabpages[0].windows.map(\.id))
            #expect(after.tabpages[0].windows[1] == initial.tabpages[0].windows[1])
            await #expect(throws: NeovimError.self) { try await editor.perform(.show(first.buffer, in: first.id)) }
            try await editor.command("close")
            await #expect(throws: NeovimError.self) { try await editor.perform(.show(notes.buffer, in: first.id)) }
        }
    }

    @Test func closeOnlyFileCreatesAnEmptyListedReplacement() async throws {
        try await withEditor { editor in
            let before = try await editor.state()
            let window = before.tabpages[0].windows[0]
            try await editor.perform(.closeFile(window.buffer, in: window.id))
            let after = try await editor.state()
            #expect(after.listedBuffers.count == 1)
            #expect(after.listedBuffers[0].id != window.buffer)
            #expect(after.tabpages[0].currentWindow == window.id)
            #expect(after.listedBuffers[0].name.isEmpty)
        }
    }

    @Test func hiddenBufferRemovalAndWindowClosureRefreshTheProjection() async throws {
        try await withSmoke { editor in
            try await editor.watchWorkspace()
            let (_, original) = try await nextWorkspace(editor, "initial layout")
            try await editor.command("badd hidden.txt")
            let (_, added) = try await nextWorkspace(editor, "listed hidden buffer") {
                $0.files.contains { $0.name.hasSuffix("hidden.txt") }
            }
            let hidden = try #require(added.files.first { $0.name.hasSuffix("hidden.txt") })
            try await editor.perform(.closeFile(hidden.id, in: added.active.currentWindow))
            let (_, removed) = try await nextWorkspace(editor, "hidden buffer removed") { !$0.files.contains(hidden) }
            #expect(removed.active == original.active)
            try await editor.command("close")
            _ = try await nextWorkspace(editor, "split removed") { $0.active.windows.count == 1 }
        }
    }

    @Test func closeRechecksModificationsAfterBufferSwitchAutocommands() async throws {
        try await withSmoke { editor in
            let target = try await editor.state().tabpages[0].windows[0]
            _ = try await editor.lua(
                """
                local b=vim.api.nvim_get_current_buf()
                vim.api.nvim_create_autocmd('BufEnter',{once=true,callback=function()
                  vim.api.nvim_buf_set_lines(b,0,1,false,{'autocommand edit'})
                end})
                """)
            await #expect(throws: NeovimError.self) {
                try await editor.perform(.closeFile(target.buffer, in: target.id))
            }
            #expect(try await editor.lines(in: target.buffer, from: 0, to: 1) == ["autocommand edit"])
        }
    }

    @Test func rapidNavigationConvergesAndHonorsWinbarAndTablineChanges() async throws {
        try await withSmoke { editor in
            try await editor.watchWorkspace()
            let (_, before) = try await nextWorkspace(editor, "initial navigation")
            try await editor.input(String(repeating: "gt", count: 101) + ":SmokeTabline<CR>:SmokeBar<CR>")
            let (_, after) = try await nextWorkspace(editor, "latest tab and plugin bars") {
                $0.active.id == before.tabs[1].id && $0.state.customTabline && $0.active.windows[0].customBar
            }
            #expect(after.active.id == (try await editor.state()).currentTabpage)
        }
    }
}
