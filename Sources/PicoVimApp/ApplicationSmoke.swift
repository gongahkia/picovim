import AppKit
import PicoVimCore
import PicoVimMac
import PicoVimPresentation

/// Exercise an actual NSApplication and isolated child. Advance only on the
/// requested layout, drawn contents or lifecycle event, never a timer.
@MainActor
final class ApplicationSmoke {
    private enum Stage: String {
        case ready, resize, second, back, focus, select, edit, refuseClose, refuseQuit, save, failed
    }

    private var stage: Stage = .ready
    private var initialWidth = 0
    private let start = ContinuousClock.now
    private var firstScreen: ContinuousClock.Instant?
    private var firstDraw: ContinuousClock.Instant?
    private var editFrames = 0
    private let root: URL
    private let board: NSPasteboard
    private let tabs: Bool
    private let files: Bool

    init(root: URL, board: NSPasteboard, tabs: Bool, files: Bool) {
        self.root = root
        self.board = board
        self.tabs = tabs
        self.files = files
    }

    func drew(_ screen: Screen, in view: EditorView) {
        if firstDraw == nil { firstDraw = .now }
        let frame = screen.frame
        func visible(_ text: String) -> Bool {
            frame.rows.contains { $0.map(\.text).joined().contains(text) }
        }
        func settled(_ splits: Int) -> Bool {
            frame.externalTabline == tabs && (view.frame.minY > 0) == tabs
                && view.fileStripCount == (files ? splits : 0)
                && frame.width == view.gridSize.columns && frame.height == view.gridSize.rows
        }
        switch stage {
        case .ready where settled(2) && visible("PicoVim input") && visible("Other split"):
            initialWidth = frame.width
            if let firstScreen, let firstDraw {
                func ms(_ end: ContinuousClock.Instant) -> Double {
                    let time = start.duration(to: end).components
                    return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
                }
                log("Smoke start to screen \(ms(firstScreen)) ms, draw \(ms(firstDraw)) ms, settled \(ms(.now)) ms")
            }
            guard
                let pid = try? String(contentsOf: root.appendingPathComponent(".smoke-pid"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines), Int32(pid) != nil
            else {
                fail("Missing child PID", view)
                return
            }
            log("Smoke child \(pid) \(root.path)")
            advance(.resize, view)
        case .resize where frame.width < initialWidth && settled(2):
            advance(.second, view)
        case .second where settled(1) && visible("Workspace two"):
            advance(.back, view)
        case .back where settled(2) && visible("Other split") && frame.mouseEnabled:
            advance(.focus, view)
        case .focus where (frame.cursor?.column ?? 0) > frame.width / 2:
            advance(.select, view)
        case .select where frame.mode == "visual" && frame.cursor?.column == 1:
            advance(.edit, view)
        case .edit where visible("input 界<Esc>--") && visible("PicoVim popover"):
            guard board.string(forType: .string) == "--" else {
                fail("Unexpected private pasteboard contents", view)
                return
            }
            advance(.refuseClose, view)
        case .edit where editFrames < 4:
            editFrames += 1
            let copied = board.string(forType: .string) == "--"
            log(
                "Smoke edit frame \(frame.sequence) mode \(frame.mode), copied \(copied), literal \(visible("界<Esc>")), float \(visible("PicoVim popover"))"
            )
        default: break
        }
    }

    // Defer AppKit mutations until drawing has returned.
    private func advance(_ next: Stage, _ view: EditorView) {
        stage = next
        log("Native smoke reached \(next.rawValue)")
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, self.stage == next else { return }
            switch next {
            case .resize:
                guard let window = view.window, let size = window.contentView?.bounds.size else {
                    self.fail("No window", view)
                    return
                }
                for delta in [90, 30, 66] {
                    window.setContentSize(NSSize(width: size.width - CGFloat(delta), height: size.height))
                }
            case .second, .back: self.keys("gt", view)
            case .focus: self.clickRightSplit(view)
            case .select: self.keys("<C-w>hgg0vl", view)
            case .edit: self.edit(view)
            case .refuseClose: self.command(.close, in: view)
            case .refuseQuit: self.command(.quit, in: view)
            case .save:
                guard self.command(.save, in: view) else { return }
                self.command(.quit, in: view)
            default: break
            }
        }
    }

    private func clickRightSplit(_ view: EditorView) {
        guard let window = view.window else {
            fail("Missing editor window", view)
            return
        }
        // Cross-check the IME's screen-space cursor anchor against mouse
        // hit testing in the neighboring split, including the reserved strips.
        let anchor = view.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let y = window.convertPoint(fromScreen: NSPoint(x: anchor.midX, y: anchor.midY)).y
        let x = view.convert(NSPoint(x: view.bounds.width * 0.58, y: 0), to: nil).x
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard
                let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            else {
                fail("Could not construct AppKit click", view)
                return
            }
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
    }

    private func edit(_ view: EditorView) {
        guard
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: "A",
                charactersIgnoringModifiers: "A", isARepeat: false, keyCode: 0)
        else {
            fail("Could not construct AppKit key", view)
            return
        }
        guard command(.copy, in: view) else { return }
        keys("<Esc>", view)
        view.keyDown(with: key)
        view.setMarkedText("ka", selectedRange: Composition.unspecified, replacementRange: Composition.unspecified)
        view.insertText(" 界<Esc>", replacementRange: Composition.unspecified)
        guard command(.paste, in: view) else { return }
        keys("jk<F6>", view)
    }

    private func keys(_ keys: String, _ view: EditorView) {
        if !view.sendInput(keys) { fail("Input was refused", view) }
    }

    // Route through the installed main menu and the window's responder chain.
    // Queue Close and Quit on the app's own event loop so a deferred terminate
    // can run its modal loop without nesting inside a main-queue callback.
    @discardableResult
    private func command(_ shortcut: Shortcut, in view: EditorView) -> Bool {
        guard let window = view.window, window.firstResponder === view else {
            fail("Editor lost first responder before Command-\(shortcut.rawValue)", view)
            return false
        }
        log("Native smoke dispatching Command-\(shortcut.rawValue)")
        if shortcut != .close && shortcut != .quit {
            // NSMenu can defer key-equivalent actions. Dispatch the installed
            // item synchronously before submitting the next synthetic input.
            let items = NSApp.mainMenu?.items.compactMap { $0.submenu }.flatMap { $0.items }
            guard
                let item = items?.first(where: {
                    $0.keyEquivalent == shortcut.rawValue && $0.keyEquivalentModifierMask.contains(.command)
                        && ($0.representedObject as? String) == shortcut.rawValue
                }), let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
            else {
                fail("No menu action for Command-\(shortcut.rawValue)", view)
                return false
            }
            return true
        }
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: shortcut.rawValue, charactersIgnoringModifiers: shortcut.rawValue,
                isARepeat: false, keyCode: shortcut == .close ? 13 : 12)
        else {
            fail("Missing event for Command-\(shortcut.rawValue)", view)
            return false
        }
        NSApp.postEvent(event, atStart: false)
        return true
    }

    func handled(_ event: WindowSession.Event, in view: EditorView) -> Bool {
        switch event {
        case .display:
            if firstScreen == nil { firstScreen = .now }
            return false
        case .closeRefused(let error):
            guard stage == .refuseClose || stage == .refuseQuit, case NeovimError.rpc(_, _, let reason) = error,
                reason.contains("E37") || reason.contains("E162")
            else {
                fail("Unexpected close refusal: \(error)", view)
                return true
            }
            if stage == .refuseClose {
                log("Native smoke preserved unsaved text on Close")
                advance(.refuseQuit, view)
            } else {
                log("Native smoke preserved unsaved text on Quit")
                advance(.save, view)
            }
        case .operationFailed(let error): fail(String(describing: error), view)
        case .closeRequiresInput: fail("Unexpected prompt", view)
        case .finished(let error):
            board.releaseGlobally()
            let file = root.appendingPathComponent("left/input.lua")
            if stage == .save, error == nil, let saved = try? String(contentsOf: file, encoding: .utf8),
                saved.hasPrefix("-- PicoVim input 界<Esc>--\n")
            {
                log("PicoVim native smoke passed")
            } else {
                log("Missing saved edit or abnormal exit: \(String(describing: error))")
            }
            return false
        }
        return true
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }

    private func fail(_ message: String, _ view: EditorView) {
        log("Native smoke (\(stage.rawValue)): \(message)")
        stage = .failed
        // Only the automatically generated smoke profile reaches this path.
        _ = view.sendInput("<Esc>:qall!<CR>")
    }
}
