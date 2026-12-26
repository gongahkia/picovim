import AppKit
import Testing

@testable import PicoVimCore
@testable import PicoVimMac

@MainActor
struct FolderListRedrawTests {
    /// Moving the cursor redraws two rows; the layer must then hold what a
    /// list drawn whole does, with nothing of the old selection left.
    @Test func movingRedrawsOnlyTheTwoRows() throws {
        _ = NSApplication.shared
        let entries = (0..<12).map {
            FolderWindow.Entry(
                name: "file\($0).swift", type: $0 < 3 ? "directory" : "file", columns: ["\($0 * 100)", "2026-12-26"])
        }
        let state = FolderWindow(
            window: 1, row: 0, column: 0, width: 60, height: 12, path: "/tmp/work/", cursor: 4, entries: entries)
        let size = CGSize(width: 480, height: 240)
        let rows = (0..<12).map { CGRect(x: 0, y: CGFloat($0) * 20, width: size.width, height: 20) }
        func window(_ state: FolderWindow) -> (NSWindow, FolderListView) {
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let view = FolderListView(frame: CGRect(origin: .zero, size: size))
            view.wantsLayer = true
            window.contentView = view
            view.show(state, rows: rows, covered: [], focused: false)
            return (window, view)
        }
        /// Each row of what the view's layer holds, top or bottom first.
        func pixels(_ view: NSView) throws -> [Data] {
            view.displayIfNeeded()
            CATransaction.flush()
            let context = try #require(
                CGContext(
                    data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                    bytesPerRow: Int(size.width) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            try #require(view.layer).render(in: context)
            let row = context.bytesPerRow * 20
            return try (0..<12).map { Data(bytes: try #require(context.data) + $0 * row, count: row) }
        }
        let (first, view) = window(state)
        let before = try pixels(view)
        #expect(Set(before).count > 6, "drawn at all")
        let moved = state.moved(to: 9)
        view.show(moved, rows: rows, covered: [], focused: false)
        let after = try pixels(view)
        let (second, whole) = window(moved)
        let expected = try pixels(whole)
        // Rows only: whole pictures take minutes to describe.
        #expect(rows.indices.filter { before[$0] != after[$0] }.count == 2)
        #expect(rows.indices.filter { after[$0] != expected[$0] }.isEmpty)
        #expect(view.accessibilityValue() as? String == "file8.swift")
        withExtendedLifetime((first, second)) {}
    }
}
