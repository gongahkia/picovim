import PicoVimCore

@MainActor
package protocol Clipboard: AnyObject {
    func read() -> String?
    func write(_ text: String) -> Bool
}

package enum EditorAction: Sendable {
    case keys(String)
    case copy, cut, paste
    case edit(EditCommand)

    @MainActor
    func perform(on editor: NeovimSession, clipboard: (any Clipboard)?) async throws {
        if case .keys(let notation) = self {
            try await editor.input(notation)
            return
        }
        guard try await !editor.awaitingPromptInput() else {
            throw NeovimError.incompatible("Answer Neovim's prompt before using this command")
        }
        switch self {
        case .keys: break
        case .copy, .cut:
            let cutting: Bool
            if case .cut = self { cutting = true } else { cutting = false }
            let selection = try await editor.selection(cutting: cutting)
            guard clipboard?.write(selection.text) == true else {
                throw NeovimError.incompatible("Could not write to the clipboard")
            }
            if cutting { try await editor.cut(selection) }
        case .paste:
            guard let text = clipboard?.read(), !text.isEmpty else { return }
            try await editor.edit(.paste(text))
        case .edit(let command): try await editor.edit(command)
        }
    }
}

/// Coalesce adjacent keystrokes only. Clipboard reads happen at delivery time
/// so a queued Copy followed by Paste sees the newly written text.
struct ActionQueue {
    private var pending: [EditorAction] = []
    private var bytes = 0
    var isEmpty: Bool { pending.isEmpty }

    mutating func append(_ action: EditorAction) -> Bool {
        if case .keys(let keys) = action {
            guard keys.utf8.count <= 4096 - bytes else { return false }
            if case .keys(var previous) = pending.last {
                pending.removeLast()
                previous.append(keys)
                pending.append(.keys(previous))
                bytes += keys.utf8.count
                return true
            }
        }
        guard pending.count < 256 else { return false }
        if case .keys(let keys) = action { bytes += keys.utf8.count }
        pending.append(action)
        return true
    }

    mutating func next() -> EditorAction? {
        guard !pending.isEmpty else { return nil }
        let item = pending.removeFirst()
        if case .keys(let keys) = item { bytes -= keys.utf8.count }
        return item
    }
}
