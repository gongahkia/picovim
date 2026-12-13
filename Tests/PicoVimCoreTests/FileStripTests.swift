import Foundation
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation
import Testing

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct FileStripTests {
    private func model(_ editor: NeovimSession) async throws -> WorkspaceProjection {
        try #require(WorkspaceProjection(try await editor.state()))
    }

    private func layout(
        _ projection: WorkspaceProjection, geometry: GridGeometry,
        transient: Bool = false, height: CGFloat = 720
    ) -> FileStripLayout {
        FileStripLayout(
            projection, geometry: geometry, viewport: CGSize(width: 1200, height: height),
            columns: projection.state.columns, rows: projection.state.rows, transient: transient)
    }

    private func verifyAllCells(_ state: EditorState, in layout: FileStripLayout, geometry: GridGeometry) {
        for row in 0..<state.rows {
            for column in 0..<state.columns {
                let box = geometry.rect(row: row, column: column)
                let point = CGPoint(x: box.midX, y: box.midY)
                let display = layout.displayPoint(point)
                guard !layout.headers.contains(where: { $0.rect.contains(display) }),
                    let inverse = layout.gridPoint(display, dragging: false),
                    abs(point.y - inverse.y) < 1e-8 && abs(point.x - inverse.x) < 1e-8
                else {
                    Issue.record("Cell \(row),\(column) is obscured or has an incorrect mouse target")
                    return
                }
            }
        }
        for header in layout.headers {
            let point = CGPoint(x: header.rect.midX, y: header.rect.midY)
            #expect(layout.gridPoint(point, dragging: false) == nil)
            #expect(layout.gridPoint(point, dragging: true) != nil)
        }
    }

    @Test func mixedSplitsPreserveEveryCellAndKeepATallNeighborContinuous() async throws {
        try await withSmoke { editor in
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            try await editor.command("SmokeHorizontal")
            let nested = try await model(editor)
            #expect(nested.active.windows.count == 3)
            for scale: CGFloat in [1, 1.5, 2] {
                let g = GridGeometry(advance: 7.5, ascent: 11, descent: 4, leading: 0, scale: scale)
                let plan = layout(nested, geometry: g)
                #expect(plan.headers.count == 3)
                #expect(plan.slices.filter { $0.clear != nil }.count == 1)
                #expect(Set(plan.headers.map { $0.rect.minY }).count == 2)
                verifyAllCells(nested.state, in: plan, geometry: g)
                let tall = try #require(nested.active.windows.max { $0.height < $1.height })
                let start = g.rect(row: tall.row, column: tall.column).origin
                let end = g.rect(row: tall.row + tall.height - 1, column: tall.column).origin
                #expect(abs((plan.displayPoint(end).y - plan.displayPoint(start).y) - (end.y - start.y)) < 1e-8)
                let space = try #require(plan.slices.last?.clear)
                let padding = CGPoint(x: space.midX, y: space.maxY - 1)
                #expect(plan.gridPoint(padding, dragging: false) == nil)
                #expect(plan.gridPoint(padding, dragging: true) != nil)
            }
        }
    }

    @Test func floatsAndCommandLinesSuspendInteriorStripsWithoutResize() async throws {
        try await withSmoke { editor in
            try await editor.setNativeTabline(true)
            try await editor.resize(width: 112, height: 30)
            try await editor.command("SmokeHorizontal")
            let g = GridGeometry(advance: 8, ascent: 12, descent: 4, leading: 0, scale: 2)
            let normal = try await model(editor)
            let before = layout(normal, geometry: g)
            try await editor.command("SmokeFloat")
            let floating = try await model(editor)
            for suspended in [layout(floating, geometry: g), layout(normal, geometry: g, transient: true)] {
                #expect(suspended.reserved == before.reserved)
                #expect(suspended.slices.count == 1)
                #expect(suspended.headers.allSatisfy { $0.window.row == 0 && !$0.window.floating })
                verifyAllCells(floating.state, in: suspended, geometry: g)
            }
            try await editor.command("SmokeFloat")
            let after = layout(try await model(editor), geometry: g)
            #expect(after.headers.map(\.rect) == before.headers.map(\.rect))
        }
    }

    @Test func staleGeometryAndCustomChromeRetainTheComposedFallback() async throws {
        try await withSmoke { editor in
            let g = GridGeometry(advance: 8, ascent: 12, descent: 4, leading: 0, scale: 1)
            let projection = try await model(editor)
            let live = layout(projection, geometry: g)
            #expect(live.headers.count == 2)
            #expect(live.reserved == 25)
            verifyAllCells(projection.state, in: live, geometry: g)
            let resizing = FileStripLayout(
                projection, geometry: g, viewport: CGSize(width: 800, height: 650), columns: 80, rows: 24)
            #expect(resizing.reserved == live.reserved)
            #expect(resizing.slices.isEmpty && resizing.headers.isEmpty)
            #expect(layout(projection, geometry: g, height: 60).reserved == 0)
            try await editor.command("SmokeBar")
            let bar = layout(try await model(editor), geometry: g)
            #expect(bar.reserved == 0 && bar.headers.isEmpty)
            try await editor.command("SmokeBar")
            try await editor.command("SmokeTabline")
            let tabs = layout(try await model(editor), geometry: g)
            #expect(tabs.reserved == 0 && tabs.headers.isEmpty)
        }
    }
}
