import AppKit
import PicoVimPresentation

/// A small settings window. Neovim's own options stay in the user's config:
/// `guifont` wins over the font here, and nothing here writes dotfiles.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var preferences: Preferences
    private let changed: (Preferences) -> Void
    private let font = NSPopUpButton()
    private let size = NSTextField()
    private let sizeStepper = NSStepper()
    private let tabs = NSPopUpButton()
    private let commandKeys = NSPopUpButton()
    private let neovim = NSTextField()
    private let shell = NSButton(
        checkboxWithTitle: "Read PATH and variables from the login shell", target: nil, action: nil)
    private let openFiles = NSPopUpButton()
    private let quitLast = NSButton(checkboxWithTitle: "Quit when the last window closes", target: nil, action: nil)

    private static let systemFont = "System Monospaced"
    private static let tabLabels: [TabPolicy: String] = [
        .composed: "Neovim tabline", .workspaces: "Native workspaces", .tabs: "Native workspaces and file tabs",
    ]
    private static let keyLabels: [Preferences.CommandKeys: String] = [
        .mac: "Mac shortcuts (⌘C, ⌘V, ⌘S…)", .neovim: "Neovim mappings (<D-…>)",
    ]
    private static let openLabels: [Preferences.OpenTarget: String] = [
        .newWindow: "A new window", .frontWindow: "The front window",
    ]

    init(_ preferences: Preferences, changed: @escaping (Preferences) -> Void) {
        self.preferences = preferences
        self.changed = changed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = "PicoVim Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        reload(preferences)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func reload(_ preferences: Preferences) {
        self.preferences = preferences
        let family = preferences.fontName.isEmpty ? Self.systemFont : preferences.fontName
        if font.item(withTitle: family) == nil { font.addItem(withTitle: family) }
        font.selectItem(withTitle: family)
        size.doubleValue = preferences.fontSize
        sizeStepper.doubleValue = preferences.fontSize
        tabs.selectItem(withTitle: Self.tabLabels[preferences.tabs] ?? "")
        commandKeys.selectItem(withTitle: Self.keyLabels[preferences.commandKeys] ?? "")
        neovim.stringValue = preferences.neovimPath
        shell.state = preferences.shellEnvironment ? .on : .off
        openFiles.selectItem(withTitle: Self.openLabels[preferences.openFiles] ?? "")
        quitLast.state = preferences.quitWithLastWindow ? .on : .off
    }

    private func build() {
        font.addItem(withTitle: Self.systemFont)
        let families = Set(
            NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask)?.compactMap {
                NSFont(name: $0, size: 12)?.familyName
            } ?? [])
        font.addItems(withTitles: families.sorted())
        size.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: Preferences.fontSizes.lowerBound)
            formatter.maximum = NSNumber(value: Preferences.fontSizes.upperBound)
            formatter.maximumFractionDigits = 1
            return formatter
        }()
        size.widthAnchor.constraint(equalToConstant: 56).isActive = true
        sizeStepper.minValue = Preferences.fontSizes.lowerBound
        sizeStepper.maxValue = Preferences.fontSizes.upperBound
        sizeStepper.increment = 1
        for (popup, labels) in [
            (tabs, TabPolicy.allCases.compactMap { Self.tabLabels[$0] }),
            (commandKeys, Preferences.CommandKeys.allCases.compactMap { Self.keyLabels[$0] }),
            (openFiles, Preferences.OpenTarget.allCases.compactMap { Self.openLabels[$0] }),
        ] {
            popup.addItems(withTitles: labels)
        }
        neovim.placeholderString = "Automatic: PATH, Homebrew, ~/.local/bin"
        neovim.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseNeovim(_:)))
        for control in [font, tabs, commandKeys, openFiles, shell, quitLast, sizeStepper] as [NSControl] {
            control.target = self
            control.action = #selector(controlChanged(_:))
        }
        size.target = self
        size.action = #selector(controlChanged(_:))
        neovim.target = self
        neovim.action = #selector(controlChanged(_:))

        func label(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.alignment = .right
            return field
        }
        func row(_ views: NSView...) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 6
            return stack
        }
        func note(_ text: String) -> NSTextField {
            // Single-line notes keep NSGridView rows at their natural height.
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.textColor = .secondaryLabelColor
            return field
        }
        let grid = NSGridView(views: [
            [label("Font:"), row(font, size, sizeStepper)],
            [NSGridCell.emptyContentView, note("Your guifont option takes priority. ⌘+ and ⌘− zoom one window.")],
            [label("Tabs:"), tabs],
            [label("Command keys:"), commandKeys],
            [label("Neovim:"), row(neovim, choose)],
            [NSGridCell.emptyContentView, note("PICOVIM_NVIM and PICOVIM_COMMAND_KEYS override these.")],
            [label("Environment:"), shell],
            [NSGridCell.emptyContentView, note("Applies when PicoVim starts from Finder or the Dock.")],
            [label("Open files in:"), openFiles],
            [label("Windows:"), quitLast],
            [NSGridCell.emptyContentView, note("Tab, Neovim and environment changes apply to new windows.")],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        ])
        window?.contentView = content
    }

    @objc private func controlChanged(_ sender: Any?) {
        var next = preferences
        let family = font.titleOfSelectedItem ?? Self.systemFont
        next.fontName = family == Self.systemFont ? "" : family
        let requested = (sender as? NSStepper) === sizeStepper ? sizeStepper.doubleValue : size.doubleValue
        next.fontSize = min(Preferences.fontSizes.upperBound, max(Preferences.fontSizes.lowerBound, requested))
        size.doubleValue = next.fontSize
        sizeStepper.doubleValue = next.fontSize
        func selected<T: Hashable>(_ popup: NSPopUpButton, _ labels: [T: String], _ current: T) -> T {
            labels.first { $0.value == popup.titleOfSelectedItem }?.key ?? current
        }
        next.tabs = selected(tabs, Self.tabLabels, next.tabs)
        next.commandKeys = selected(commandKeys, Self.keyLabels, next.commandKeys)
        next.openFiles = selected(openFiles, Self.openLabels, next.openFiles)
        next.neovimPath = neovim.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        next.shellEnvironment = shell.state == .on
        next.quitWithLastWindow = quitLast.state == .on
        guard next != preferences else { return }
        preferences = next
        changed(next)
    }

    @objc private func chooseNeovim(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the nvim executable"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.neovim.stringValue = url.path
            self.controlChanged(nil)
        }
    }

    // Commit an edited text field when the window closes.
    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        controlChanged(nil)
    }
}
