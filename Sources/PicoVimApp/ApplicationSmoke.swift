import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// Unattended check for a real AppKit window. Created only for --smoke-test
/// with a disposable profile. Advance on actual draw and lifecycle callbacks.
@MainActor
final class ApplicationSmoke {
    private enum Stage: String { case ready, edit, refuse, save, failed }
    private var stage: Stage = .ready
    private let root: URL
    var requestClose: () -> Void = {}

    init(root: URL) { self.root = root }

    func drew(_ screen: Screen, in view: EditorView) {
        guard stage == .ready || stage == .edit else { return }
        func visible(_ text: String) -> Bool {
            screen.frame.rows.contains { $0.map(\.text).joined().contains(text) }
        }
        if stage == .ready, visible("PicoVim input") && visible("Other split") {
            stage = .edit
            print("Native smoke drew the initial splits")
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard
                    let key = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                        windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: "A",
                        charactersIgnoringModifiers: "A", isARepeat: false, keyCode: 0)
                else {
                    self.fail("Could not construct AppKit key", view)
                    return
                }
                view.keyDown(with: key)
                view.setMarkedText(
                    "ka", selectedRange: Composition.unspecified, replacementRange: Composition.unspecified)
                view.insertText(" 界<Esc>", replacementRange: Composition.unspecified)
                guard view.sendInput("jk<F6>") else {
                    self.fail("Input was refused", view)
                    return
                }
            }
        } else if stage == .edit, visible("input 界<Esc>") && visible("PicoVim popover") {
            stage = .refuse
            print("Native smoke drew literal input and mapped float")
            DispatchQueue.main.async { [weak self] in self?.requestClose() }
        }
    }

    func handled(_ event: WindowSession.Event, in view: EditorView) -> Bool {
        switch event {
        case .display: return false
        case .closeRefused(let error):
            guard stage == .refuse, case NeovimError.rpc(_, _, let reason) = error,
                reason.contains("E37") || reason.contains("E162")
            else {
                fail("Unexpected close refusal: \(error)", view)
                return true
            }
            stage = .save
            print("Native smoke preserved unsaved text")
            let item = NSMenuItem()
            item.representedObject = Shortcut.save.rawValue
            view.menuCommand(item)
            requestClose()
        case .operationFailed(let error): fail(String(describing: error), view)
        case .closeRequiresInput: fail("Unexpected prompt", view)
        case .finished(let error):
            let file = root.appendingPathComponent("left/input.lua")
            if stage == .save, error == nil, let saved = try? String(contentsOf: file, encoding: .utf8),
                saved.hasPrefix("-- PicoVim input 界<Esc>\n")
            {
                print("PicoVim native smoke passed")
            } else {
                diagnostic("Missing saved edit or abnormal exit: \(String(describing:error))")
            }
            return false
        }
        return true
    }

    private func diagnostic(_ message: String) {
        FileHandle.standardError.write(Data("Native smoke (\(stage.rawValue)): \(message)\n".utf8))
    }

    private func fail(_ message: String, _ view: EditorView) {
        diagnostic(message)
        stage = .failed
        // Only the automatically generated smoke profile reaches this path.
        _ = view.sendInput("<Esc>:qall!<CR>")
    }
}
