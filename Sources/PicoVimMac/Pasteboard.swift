import AppKit
import PicoVimPresentation

@MainActor
package final class Pasteboard: Clipboard {
    private let board: NSPasteboard

    package init(_ board: NSPasteboard = .general) { self.board = board }

    package func read() -> String? { board.string(forType: .string) }

    package func write(_ text: String) -> Bool {
        board.clearContents()
        return board.setString(text, forType: .string)
    }
}
