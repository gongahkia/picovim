import AppKit
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation
import Testing

@testable import PicoVimMac

@MainActor
struct TabStripTests {
    @Test func fileButtonsChangeOnlyTheirOwnSplit() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            host.update(model)
            host.layoutSubtreeIfNeeded()
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(strips.count == 2)
            #expect(!strips[0].frame.intersects(strips[1].frame))
            let windows = model.active.windows.sorted { $0.column < $1.column }
            var submitted: WorkspaceAction?
            view.sendAction = {
                guard case .workspace(let command) = $0 else { return false }
                submitted = command
                return true
            }
            let tab = try #require(
                strips[1].subviews.compactMap { $0 as? NSButton }.first {
                    $0.title == model.title(for: windows[0].buffer)
                })
            tab.performClick(nil)
            let action = try #require(submitted)
            try await editor.perform(action)
            let after = try await editor.state().tabpages[0]
            #expect(after.currentWindow == windows[1].id)
            #expect(after.windows.allSatisfy { $0.buffer == windows[0].buffer })
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func aTallSplitBesideStackedOnesIsPaintedOnceWhenSeeThrough() async throws {
        _ = NSApplication.shared
        let profile = try Profile(
            config: """
                vim.o.shortmess = vim.o.shortmess .. 'I' vim.o.termguicolors = true
                vim.api.nvim_create_autocmd('VimEnter', { callback = function()
                  vim.api.nvim_buf_set_name(0, 'tall.txt')
                  local lines = {} for i = 1, 60 do lines[i] = 'MMMM' end
                  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
                  vim.cmd('vsplit | wincmd l | split | wincmd h')
                end })
                """)
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 80, height: 24)
        do {
            _ = try await nextMatch(in: editor.frames, "text") { $0.rows[10].first?.text == "M" }
            try await editor.setNativeTabline(true)
            var frame = try await nextMatch(in: editor.frames, "splits") { $0.externalTabline }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            try #require(model.active.windows.count == 3)
            while frame.width != model.state.columns || frame.height != model.state.rows
                || !frame.rows[20].prefix(4).allSatisfy({ $0.text == "M" })
            {
                frame = try await nextMatch(in: editor.frames, "text") { _ in true }
            }
            let view = EditorView(demo: false, scale: 1)
            view.opacity = 0.5
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            view.setFrameSize(NSSize(width: 900, height: 620))
            host.update(model)
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let tall = try #require(model.active.windows.first { $0.column == 0 })
            // Beside the text, from below the strip to the pane's end: one
            // coat of the background, and no text from the first drawing.
            let cell = view.cellsRect(row: tall.row, column: 10, width: 1)
            let end = view.cellsRect(row: tall.row + tall.height - 1, column: 10, width: 1).maxY
            let scale = CGFloat(image.pixelsWide) / view.bounds.width
            for y in stride(from: cell.minY + 2, to: end - 2, by: 3) {
                let color = try #require(image.colorAt(x: Int(cell.midX * scale), y: Int(y * scale)))
                #expect(abs(color.alphaComponent - 0.5) < 0.02, "alpha \(color.alphaComponent) at \(y)")
            }
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func draggingATabSlidesItsNeighboursAndSendsTheNewPlace() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            try await editor.perform(.create)
            try await editor.perform(.create)
            let model = try #require(WorkspaceProjection(try await editor.state()))
            try #require(model.tabs.count == 4)
            let strip = TabStrip(frame: CGRect(x: 0, y: 0, width: 800, height: 30))
            var submitted: [WorkspaceAction] = []
            strip.submit = { submitted.append($0) }
            strip.update(model)
            strip.layoutSubtreeIfNeeded()
            let buttons = strip.subviews.compactMap { $0 as? TabButton }.filter { !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            try #require(buttons.count == 4)
            let slots = buttons.map(\.frame)
            let width = slots[1].minX - slots[0].minX

            // Picked up by the middle and carried just over two places right.
            #expect(strip.beginDrag(buttons[0], at: slots[0].midX))
            strip.drag(buttons[0], to: slots[0].midX + 2.2 * width)
            #expect(abs(buttons[0].frame.minX - (slots[0].minX + 2.2 * width)) < 1)
            #expect(buttons[1].frame.minX == slots[0].minX && buttons[2].frame.minX == slots[1].minX)
            #expect(buttons[3].frame.minX == slots[3].minX)
            // Neovim's order does not change the strip mid-drag.
            strip.update(model)
            strip.layoutSubtreeIfNeeded()
            #expect(buttons[1].frame.minX == slots[0].minX)
            strip.endDrag(buttons[0])
            #expect(buttons[0].frame == slots[2])
            guard case .reorder(let moved, let target) = try #require(submitted.last) else {
                Issue.record("expected a reorder")
                return
            }
            #expect(moved == model.tabs[0].id && target == 2)

            // The new order holds until Neovim's catches up, then Neovim's is used.
            strip.update(model)
            strip.layoutSubtreeIfNeeded()
            #expect(buttons[0].frame == slots[2] && buttons[1].frame == slots[0])
            try await editor.perform(submitted.last!)
            let after = try #require(WorkspaceProjection(try await editor.state()))
            #expect(after.tabs.map(\.id)[2] == model.tabs[0].id)
            strip.update(after)
            strip.layoutSubtreeIfNeeded()
            #expect(buttons[0].frame == slots[2] && buttons[3].frame == slots[3])

            // Put back where it started: nothing is sent.
            let count = submitted.count
            #expect(strip.beginDrag(buttons[3], at: slots[3].midX))
            strip.drag(buttons[3], to: slots[3].midX - 0.3 * width)
            strip.endDrag(buttons[3])
            #expect(submitted.count == count && buttons[3].frame == slots[3])
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func dropsTargetTheSplitUnderThePointerStripIncluded() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            host.update(model)
            host.layoutSubtreeIfNeeded()
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(strips.count == 2)
            let windows = model.active.windows.filter { !$0.floating }.sorted { $0.column < $1.column }
            // On each strip, and in each split's text below it.
            for (strip, window) in zip(strips, windows) {
                let onStrip = view.dropTarget(at: CGPoint(x: strip.frame.midX, y: strip.frame.midY))
                #expect(onStrip?.window == window.id)
                let below = view.dropTarget(at: CGPoint(x: strip.frame.midX, y: strip.frame.maxY + 40))
                #expect(below?.window == window.id)
                #expect(onStrip?.rect.contains(strip.frame) == true)
            }
            #expect(view.dropTarget(at: CGPoint(x: -5, y: -5)) == nil)
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func aFileTabCarriedOutShowsInAnotherSplitOrANewWorkspace() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            host.frame = CGRect(x: 0, y: 0, width: 1000, height: 600)
            view.display(try #require(Screen(frame)))
            host.update(model)
            host.layoutSubtreeIfNeeded()
            var submitted: [WorkspaceAction] = []
            view.sendAction = {
                if case .workspace(let command) = $0 { submitted.append(command) }
                return true
            }
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(strips.count == 2)
            let windows = model.active.windows.filter { !$0.floating }.sorted { $0.column < $1.column }
            let strip = strips[0]
            let tabs = strip.subviews.compactMap { $0 as? TabButton }.filter { !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            let tab = try #require(tabs.first)
            let buffer = model.files[0].id
            let home = tab.frame
            func carry(to point: CGPoint) {
                #expect(strip.beginDrag(tab, at: home.midX))
                strip.drag(tab, to: strip.convert(point, from: view))
                strip.endDrag(tab)
            }

            // Onto the other split's text: shown there; the tab stays put.
            carry(to: CGPoint(x: strips[1].frame.midX, y: strips[1].frame.maxY + 60))
            guard case .show(let shown, let target)? = submitted.last else {
                Issue.record("expected show")
                return
            }
            #expect(shown == buffer && target == windows[1].id && tab.frame == home && tab.alphaValue == 1)

            // Onto its own split: nothing happens.
            let count = submitted.count
            carry(to: CGPoint(x: strip.frame.midX, y: strip.frame.maxY + 60))
            #expect(submitted.count == count && tab.frame == home)

            // Onto the workspace bar, above the editor: a new workspace.
            #expect(strip.beginDrag(tab, at: home.midX))
            strip.drag(tab, to: strip.convert(CGPoint(x: 300, y: 15), from: host))
            let bar = try #require(host.subviews.compactMap { $0 as? TabStrip }.first)
            #expect(bar.dropHighlighted)
            strip.endDrag(tab)
            #expect(!bar.dropHighlighted)
            guard case .newWorkspace(let opened)? = submitted.last else {
                Issue.record("expected a new workspace")
                return
            }
            #expect(opened == buffer)
            try await editor.perform(submitted.last!)
            let after = try await editor.state()
            #expect(after.tabpages.count == model.state.tabpages.count + 1)
            let current = try #require(after.tabpages.first { $0.id == after.currentTabpage })
            #expect(current.windows.map(\.buffer) == [buffer])
            #expect(after.buffers.count == model.state.buffers.count)

            // The menu does the same without a bar to drop on.
            let click = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let entry = try #require(tab.menu(for: click)?.items.first { $0.title == "Open in New Workspace" })
            guard case .newWorkspace(let chosen)? = entry.representedObject as? WorkspaceAction else {
                Issue.record("expected the menu to open a new workspace")
                return
            }
            #expect(chosen == buffer)

            // Out and back in again: an ordinary reorder, here to the same place.
            let before = submitted.count
            #expect(strip.beginDrag(tab, at: home.midX))
            strip.drag(tab, to: CGPoint(x: home.midX, y: strip.bounds.height + 80))
            strip.drag(tab, to: CGPoint(x: home.midX, y: strip.bounds.midY))
            strip.endDrag(tab)
            #expect(submitted.count == before && tab.frame == home)
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func aDragRestingAtTheEdgeScrollsAnOverflowingStrip() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            for _ in 0..<8 { try await editor.perform(.create) }
            try await editor.perform(.select(try await editor.state().tabpages[0].id))
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let strip = TabStrip(frame: CGRect(x: 0, y: 0, width: 420, height: 30))
            var submitted: [WorkspaceAction] = []
            strip.submit = { submitted.append($0) }
            strip.update(model)
            strip.layoutSubtreeIfNeeded()
            let visible = strip.subviews.compactMap { $0 as? TabButton }.filter { !$0.isHidden }
                .sorted { $0.frame.minX < $1.frame.minX }
            try #require(visible.count >= 2 && visible.count < model.tabs.count)
            let first = visible[0]
            #expect(strip.beginDrag(first, at: first.frame.midX))
            let edge = visible.last!.frame.maxX - 4
            strip.drag(first, to: edge)
            for _ in 0..<20 { strip.dragRested(first) }
            strip.endDrag(first)
            guard case .reorder(let tab, let target)? = submitted.last else {
                Issue.record("expected a reorder")
                return
            }
            // Carried past the tabs that were visible, to the end.
            #expect(tab == model.tabs[0].id && target == model.tabs.count - 1)
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func breadcrumbsSitAtTheRightOfTheirWindowsStripOnly() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            host.update(model)
            let windows = model.active.windows.sorted { $0.column < $1.column }
            let outline = SymbolOutline([
                Symbol(name: "Point", depth: 0, line: 0, firstLine: 0, lastLine: 9),
                Symbol(name: "x", depth: 1, line: 2, firstLine: 2, lastLine: 2),
                Symbol(name: "y", depth: 1, line: 3, firstLine: 3, lastLine: 3),
            ])
            let crumbs = outline.breadcrumbs(at: 2)
            view.showBreadcrumbs(crumbs, in: windows[1].id)
            host.layoutSubtreeIfNeeded()
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(strips.count == 2)
            for strip in strips { strip.layoutSubtreeIfNeeded() }
            #expect(!strips[0].subviews.contains { $0 is BreadcrumbBar })
            let bar = try #require(strips[1].subviews.compactMap { $0 as? BreadcrumbBar }.first)
            #expect(!bar.isHidden && bar.frame.maxX == strips[1].bounds.width)
            #expect(bar.frame.width <= (strips[1].bounds.width * 0.45).rounded())
            let titles = bar.subviews.compactMap { ($0 as? NSButton)?.title }
            #expect(titles == ["Point", "x"])
            // The file tabs share out only what is left of it.
            let tabs = strips[1].subviews.filter {
                $0 is NSButton && !$0.isHidden && $0.frame.height == strips[1].bounds.height
            }
            #expect(!tabs.isEmpty)
            #expect(tabs.allSatisfy { $0.frame.maxX <= bar.frame.minX + 0.5 })
            // Moving to the other window takes the trail with it; clearing removes it.
            view.showBreadcrumbs(crumbs, in: windows[0].id)
            #expect(strips[0].subviews.contains { $0 is BreadcrumbBar })
            #expect(!strips[1].subviews.contains { $0 is BreadcrumbBar })
            view.showBreadcrumbs([], in: nil)
            #expect(!strips.contains { $0.subviews.contains { $0 is BreadcrumbBar } })
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func scrollbarsSitAtEachWindowsRightEdgeBelowItsStrip() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: 112, height: 32)
        do {
            _ = try await nextMatch(in: editor.frames, "smoke profile") {
                $0.rows.contains { $0.map(\.text).joined().contains("Other split") }
            }
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            let frame = try await nextMatch(in: editor.frames, "native tabline") {
                $0.height == 30 && $0.externalTabline
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            let host = EditorHost(editor: view, fileTabs: true)
            view.display(try #require(Screen(frame)))
            host.update(model)
            host.layoutSubtreeIfNeeded()
            let windows = model.active.windows.sorted { $0.column < $1.column }
            let states = windows.map {
                ScrollWindow(
                    window: $0.id.rawValue, row: $0.row, column: $0.column, width: $0.width, height: $0.height,
                    top: 1, bottom: 10, cursor: 3, lines: 100, diagnostics: [0, 1], search: [1, 0], git: [0, 2])
            }
            view.showScrollbars(states)
            let bars = view.subviews.compactMap { $0 as? ScrollMarkers }.sorted { $0.frame.minX < $1.frame.minX }
            try #require(bars.count == 2)
            let strips = view.subviews.compactMap { $0 as? TabStrip }.sorted { $0.frame.minX < $1.frame.minX }
            for (bar, (window, strip)) in zip(bars, zip(windows, strips)) {
                let geometry = view.renderer.geometry
                let right = geometry.rect(row: window.row, column: window.column + window.width).minX
                #expect(bar.frame.maxX == right && bar.frame.width == ScrollMarkers.width)
                // Below the window's file strip, as tall as the window.
                #expect(bar.frame.minY >= strip.frame.maxY - 0.5)
                #expect(abs(bar.frame.height - geometry.cell.height * CGFloat(window.height)) < 0.5)
            }
            var requested: (Int, Int)?
            view.scrollRequested = { requested = ($0, $1) }
            bars[1].scrollTo(42)
            #expect(requested?.0 == windows[1].id.rawValue && requested?.1 == 42)
            // Fewer windows remove their bars; none clears them all.
            view.showScrollbars([states[0]])
            #expect(view.subviews.compactMap { $0 as? ScrollMarkers }.count == 1)
            view.showScrollbars([])
            #expect(!view.subviews.contains { $0 is ScrollMarkers })
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func nativeWorkspaceSelectionUsesHandlesAndReservesHeight() async throws {
        _ = NSApplication.shared
        let profile = try Profile.smoke()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch()
        do {
            _ = try await nextMatch(in: editor.frames, "smoke workspace") {
                $0.rows.contains { $0.map(\.text).joined().contains("PicoVim input") }
            }
            let model = try #require(WorkspaceProjection(try await editor.state()))
            let view = EditorView(demo: false, scale: 2)
            var selected: TabpageID?
            view.sendAction = {
                if case .workspace(.select(let tab)) = $0 {
                    selected = tab
                    return true
                }
                return false
            }
            let host = EditorHost(editor: view)
            let original = view.frame.height
            host.update(model)
            host.layoutSubtreeIfNeeded()
            #expect(view.frame.height == original - 30)
            let bar = try #require(host.subviews.compactMap { $0 as? TabStrip }.first)
            let notes = try #require(
                bar.subviews.compactMap { $0 as? NSButton }.first { $0.title.contains("notes.txt") })
            notes.performClick(nil)
            #expect(selected == model.tabs[1].id)
            host.update(nil)
            host.layoutSubtreeIfNeeded()
            #expect(bar.isHidden && view.frame.height == original)

            // One workspace needs no bar; a second brings it back.
            host.update(model)
            for tab in model.tabs.dropFirst() { try await editor.perform(.close(tab.id)) }
            let single = try #require(WorkspaceProjection(try await editor.state()))
            try #require(single.tabs.count == 1)
            host.update(single)
            host.layoutSubtreeIfNeeded()
            #expect(bar.isHidden && view.frame.height == original)
            try await editor.perform(.newWorkspace(single.files[0].id))
            host.update(WorkspaceProjection(try await editor.state()))
            host.layoutSubtreeIfNeeded()
            #expect(!bar.isHidden && view.frame.height == original - 30)
            try await editor.shutdown()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }
}
