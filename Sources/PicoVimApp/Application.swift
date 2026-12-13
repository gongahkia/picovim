import AppKit
import PicoVimMac
import PicoVimPresentation

enum LaunchMode: String {
    case normal = ""
    case demo = "--demo"
    case smoke = "--smoke"
    case verify = "--smoke-test"
}

@main
@MainActor
struct PicoVim {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var editor: EditorWindowController?
    private var pendingQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let nativeShortcuts = ProcessInfo.processInfo.environment["PICOVIM_COMMAND_KEYS"] != "neovim"
        installMenus(nativeShortcuts: nativeShortcuts)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        do {
            let flags = Array(CommandLine.arguments.dropFirst())
            let arguments = flags.filter { !["--tabs", "--workspaces", "--no-tabs"].contains($0) }
            guard arguments.count <= 1, let mode = LaunchMode(rawValue: arguments.first ?? "") else {
                let alert = NSAlert()
                alert.messageText = "Unknown PicoVim arguments"
                alert.informativeText =
                    "Run picovim [--smoke | --demo] [--tabs | --workspaces | --no-tabs]."
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
            let tabs =
                mode != .demo && !flags.contains("--no-tabs")
                && (flags.contains("--tabs") || flags.contains("--workspaces") || mode != .normal)
            let controller = try EditorWindowController(
                mode: mode, nativeShortcuts: nativeShortcuts, tabs: tabs,
                files: tabs && !flags.contains("--workspaces"))
            editor = controller
            controller.closeCompleted = { [weak self] allow in
                guard let self else { return }
                if self.pendingQuit {
                    self.pendingQuit = false
                    NSApp.reply(toApplicationShouldTerminate: allow)
                } else if allow {
                    NSApp.terminate(nil)
                }
            }
            controller.start()
        } catch {
            if CommandLine.arguments.contains("--smoke-test") {
                FileHandle.standardError.write(Data("Could not start smoke test: \(error)\n".utf8))
                exit(1)
            }
            let alert = NSAlert(error: error)
            alert.messageText = "Could not prepare the isolated session"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let editor, !editor.finished else { return .terminateNow }
        if editor.window?.attachedSheet != nil { return .terminateCancel }
        if !pendingQuit {
            pendingQuit = true
            editor.requestClose()
        }
        return .terminateLater
    }

    private func installMenus(nativeShortcuts: Bool) {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            bar.addItem(item)
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        func command(_ menu: NSMenu, _ label: String, _ shortcut: Shortcut) {
            let item = menu.addItem(
                withTitle: label, action: #selector(EditorView.menuCommand(_:)),
                keyEquivalent: nativeShortcuts ? shortcut.rawValue.lowercased() : "")
            item.representedObject = shortcut.rawValue
            if shortcut == .redo { item.keyEquivalentModifierMask = [.command, .shift] }
        }
        let app = menu("PicoVim")
        app.addItem(
            withTitle: "About PicoVim", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide PicoVim", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h"
        )
        .keyEquivalentModifierMask = [.option, .command]
        app.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(
            withTitle: "Quit PicoVim", action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: nativeShortcuts ? "q" : "")
        let file = menu("File")
        command(file, "New Buffer", .new)
        command(file, "Open…", .open)
        command(file, "Save", .save)
        file.addItem(.separator())
        file.addItem(
            withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: nativeShortcuts ? "w" : "")
        let edit = menu("Edit")
        command(edit, "Undo", .undo)
        command(edit, "Redo", .redo)
        edit.addItem(.separator())
        command(edit, "Cut", .cut)
        command(edit, "Copy", .copy)
        command(edit, "Paste", .paste)
        command(edit, "Select All", .selectAll)
        let window = menu("Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(
            withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        NSApp.mainMenu = bar
    }
}
