import AppKit
import PicoVimPresentation

/// A small settings window. Neovim's own options stay in the user's config:
/// `guifont` wins over the font here, and nothing here writes dotfiles.
@MainActor
package final class SettingsWindowController: NSWindowController, NSWindowDelegate {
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
    private let shellInteractive = NSButton(
        checkboxWithTitle: "Include interactive startup files such as .zshrc", target: nil, action: nil)
    private let openFiles = NSPopUpButton()
    private let quitLast = NSButton(checkboxWithTitle: "Quit when the last window closes", target: nil, action: nil)
    private let windowTabs = NSButton(
        checkboxWithTitle: "Open new windows as tabs of the front window", target: nil, action: nil)
    private let holdToRepeat = NSButton(
        checkboxWithTitle: "Hold a key to repeat it (instead of the accent menu)", target: nil, action: nil)
    private let surfaces: [(NativeSurface, NSButton)] = NativeSurface.allCases.map {
        ($0, NSButton(checkboxWithTitle: $0.title, target: nil, action: nil))
    }
    private let optionMeta = NSPopUpButton()
    private let weight = NSPopUpButton()
    private let ligatures = NSButton(
        checkboxWithTitle: "Ligatures, such as -> and != (in fonts that have them)", target: nil, action: nil)
    private let padding = NSTextField()
    private let paddingStepper = NSStepper()
    private let opacity = NSSlider(value: 1, minValue: 0.3, maxValue: 1, target: nil, action: nil)
    private let opacityValue = NSTextField(labelWithString: "100%")
    private let blur = NSButton(
        checkboxWithTitle: "Blur the desktop behind translucent windows", target: nil, action: nil)
    private let useBackground = NSButton(
        checkboxWithTitle: "Background when Neovim sets none:", target: nil, action: nil)
    private let backgroundWell = NSColorWell()
    private let animate = NSButton(checkboxWithTitle: "Animate cursor movement", target: nil, action: nil)
    private let smoothScroll = NSButton(checkboxWithTitle: "Smooth scrolling", target: nil, action: nil)
    private let multigrid = NSButton(
        checkboxWithTitle: "Draw each Neovim window separately (experimental, new windows)", target: nil,
        action: nil)
    private let particles = NSPopUpButton()
    private let copyShine = NSButton(checkboxWithTitle: "Shine across text as you copy it", target: nil, action: nil)
    private let floatShadows = NSButton(
        checkboxWithTitle: "Shadows under floating windows (with separate windows)", target: nil, action: nil)
    private let floatBlur = NSButton(
        checkboxWithTitle: "Blur behind see-through floats (with separate windows)", target: nil, action: nil)
    private let windowAnimations = NSButton(
        checkboxWithTitle: "Animate splits opening, closing and resizing (with separate windows)", target: nil,
        action: nil)
    private let speed = NSSlider(value: 0.12, minValue: 0.04, maxValue: 0.4, target: nil, action: nil)
    private let trail = NSSlider(value: 0.7, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let iconColors = IconPicker()
    private let iconTheme = NSPopUpButton()
    private let ghosttyNote = NSTextField(labelWithString: "")

    private static let systemFont = "System Monospaced"
    private static let tabLabels: [TabPolicy: String] = [
        .composed: "Neovim tabline", .workspaces: "Native workspaces", .tabs: "Native workspaces and file tabs",
    ]
    private static let keyLabels: [Preferences.CommandKeys: String] = [
        .mac: "Mac shortcuts (⌘C, ⌘V, ⌘S…)", .neovim: "Neovim mappings (<D-…>)",
    ]
    private static let optionLabels: [Preferences.OptionKey: String] = [
        .off: "Types special characters (å, ∑, accents)", .left: "Left Option sends Meta (<M-x>)",
        .right: "Right Option sends Meta (<M-x>)", .both: "Both send Meta (<M-x>)",
    ]
    private static let openLabels: [Preferences.OpenTarget: String] = [
        .newWindow: "A new window", .frontWindow: "The front window",
    ]

    package init(_ preferences: Preferences, changed: @escaping (Preferences) -> Void) {
        self.preferences = preferences
        self.changed = changed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 590),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "PicoVim Settings"
        // The content view draws the background, title bar included, so all
        // of it can be as see-through as the editor.
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 600, height: 320)
        super.init(window: window)
        window.delegate = self
        build()
        reload(preferences)
        window.center()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { return nil }

    package func reload(_ preferences: Preferences) {
        self.preferences = preferences
        updateTranslucency()
        let family = preferences.fontName.isEmpty ? Self.systemFont : preferences.fontName
        if font.item(withTitle: family) == nil { font.addItem(withTitle: family) }
        font.selectItem(withTitle: family)
        size.doubleValue = preferences.fontSize
        sizeStepper.doubleValue = preferences.fontSize
        tabs.selectItem(withTitle: Self.tabLabels[preferences.tabs] ?? "")
        commandKeys.selectItem(withTitle: Self.keyLabels[preferences.commandKeys] ?? "")
        neovim.stringValue = preferences.neovimPath
        shell.state = preferences.shellEnvironment ? .on : .off
        shellInteractive.state = preferences.shellInteractive ? .on : .off
        shellInteractive.isEnabled = preferences.shellEnvironment
        openFiles.selectItem(withTitle: Self.openLabels[preferences.openFiles] ?? "")
        quitLast.state = preferences.quitWithLastWindow ? .on : .off
        windowTabs.state = preferences.windowTabs ? .on : .off
        for (surface, box) in surfaces { box.state = preferences.nativeSurfaces.contains(surface) ? .on : .off }
        holdToRepeat.state = preferences.holdToRepeat ? .on : .off
        optionMeta.selectItem(withTitle: Self.optionLabels[preferences.optionKey] ?? "")
        weight.selectItem(withTitle: preferences.fontWeight.rawValue.capitalized)
        ligatures.state = preferences.ligatures ? .on : .off
        padding.doubleValue = preferences.padding
        paddingStepper.doubleValue = preferences.padding
        opacity.doubleValue = preferences.opacity
        opacityValue.stringValue = "\(Int((preferences.opacity * 100).rounded()))%"
        blur.state = preferences.blur ? .on : .off
        blur.isEnabled = preferences.opacity < 1
        useBackground.state = preferences.backgroundRGB == nil ? .off : .on
        backgroundWell.isEnabled = preferences.backgroundRGB != nil
        let rgb = preferences.backgroundRGB ?? 0x2e3440
        backgroundWell.color = NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        animate.state = preferences.cursorAnimation ? .on : .off
        smoothScroll.state = preferences.smoothScroll ? .on : .off
        multigrid.state = preferences.multigrid ? .on : .off
        floatShadows.state = preferences.floatShadows ? .on : .off
        windowAnimations.state = preferences.windowAnimations ? .on : .off
        floatBlur.state = preferences.floatBlur ? .on : .off
        copyShine.state = preferences.copyShine ? .on : .off
        particles.selectItem(withTitle: preferences.cursorParticles.title)
        iconColors.colors = preferences.iconColors
        iconColors.theme = preferences.iconTheme
        iconTheme.selectItem(withTitle: preferences.iconTheme.title)
        speed.doubleValue = preferences.cursorDuration
        trail.doubleValue = preferences.cursorTrail
        speed.isEnabled = preferences.cursorAnimation
        trail.isEnabled = preferences.cursorAnimation
    }

    private func build() {
        font.addItem(withTitle: Self.systemFont)
        Task { [weak self] in
            let families = await Task.detached(priority: .userInitiated) { FixedWidthFonts.families() }.value
            self?.offer(families)
        }
        size.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: Preferences.fontSizes.lowerBound)
            formatter.maximum = NSNumber(value: Preferences.fontSizes.upperBound)
            formatter.maximumFractionDigits = 1
            return formatter
        }()
        sizeStepper.minValue = Preferences.fontSizes.lowerBound
        sizeStepper.maxValue = Preferences.fontSizes.upperBound
        sizeStepper.increment = 1
        for (popup, labels) in [
            (tabs, TabPolicy.allCases.compactMap { Self.tabLabels[$0] }),
            (commandKeys, Preferences.CommandKeys.allCases.compactMap { Self.keyLabels[$0] }),
            (openFiles, Preferences.OpenTarget.allCases.compactMap { Self.openLabels[$0] }),
            (optionMeta, Preferences.OptionKey.allCases.compactMap { Self.optionLabels[$0] }),
            (particles, ParticleMode.allCases.map(\.title)),
            (iconTheme, AppIcon.Theme.allCases.map(\.title)),
        ] {
            popup.addItems(withTitles: labels)
        }
        neovim.placeholderString = "Automatic: PATH, Homebrew, ~/.local/bin"
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseNeovim(_:)))
        weight.addItems(withTitles: Preferences.FontWeight.allCases.map { $0.rawValue.capitalized })
        padding.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: Preferences.paddings.lowerBound)
            formatter.maximum = NSNumber(value: Preferences.paddings.upperBound)
            formatter.maximumFractionDigits = 0
            return formatter
        }()
        paddingStepper.minValue = Preferences.paddings.lowerBound
        paddingStepper.maxValue = Preferences.paddings.upperBound
        paddingStepper.increment = 1
        for slider in [opacity, speed, trail] {
            slider.isContinuous = true
        }
        let ghostty = NSButton(title: "Import from Ghostty", target: self, action: #selector(importGhostty(_:)))
        for control in [
            font, tabs, commandKeys, openFiles, shell, shellInteractive, quitLast, windowTabs, holdToRepeat,
            sizeStepper,
            optionMeta,
            weight,
            ligatures,
            padding,
            paddingStepper, opacity, blur, useBackground, backgroundWell, animate, smoothScroll, multigrid,
            floatShadows, floatBlur, windowAnimations, particles, copyShine,
            speed,
            trail, iconColors, iconTheme,
        ] as [NSControl] {
            control.target = self
            control.action = #selector(controlChanged(_:))
        }
        size.target = self
        size.action = #selector(controlChanged(_:))
        neovim.target = self
        neovim.action = #selector(controlChanged(_:))

        func note(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.textColor = .secondaryLabelColor
            return field
        }
        func sized(_ view: NSView, _ width: CGFloat? = nil) -> SettingsRow.Item { .init(view: view, width: width) }
        let general = SettingsPage(
            title: "General",
            rows: [
                SettingsRow("Tabs", [tabs], keywords: "tab bar tabline file strips"),
                SettingsRow("Command keys", [commandKeys], keywords: "shortcuts keyboard cmd"),
                SettingsRow("Option key", [optionMeta], keywords: "alt keyboard"),
                SettingsRow(
                    "Neovim", items: [sized(neovim, 300), sized(choose)],
                    note: "PICOVIM_NVIM and PICOVIM_COMMAND_KEYS override these.", keywords: "path executable nvim"),
                SettingsRow("Environment", [shell]),
                SettingsRow(
                    "Environment", [shellInteractive],
                    note:
                        "Applies when PicoVim starts from Finder or the Dock. After the first launch Neovim starts with what the shell last reported and takes any changes when it answers.",
                    keywords: "startup speed launch"),
                SettingsRow("Open files in", [openFiles], keywords: "finder"),
                SettingsRow("Windows", [quitLast]),
                SettingsRow("Windows", [windowTabs]),
                SettingsRow("Keys", [holdToRepeat], keywords: "keyboard"),
            ], outro: "Tab, Neovim and environment changes apply to new windows.")
        ghosttyNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ghosttyNote.textColor = .secondaryLabelColor
        let appearance = SettingsPage(
            title: "Appearance",
            rows: [
                SettingsRow(
                    "Font", items: [sized(font, 240), sized(size, 56), sized(sizeStepper)], keywords: "typeface size"),
                SettingsRow("Weight", [weight], keywords: "bold font"),
                SettingsRow(
                    "Ligatures", [ligatures],
                    note: "Your guifont option takes priority over these. ⌘+ and ⌘− zoom one window.", keywords: "font"),
                SettingsRow(
                    "Padding", items: [sized(padding, 44), sized(paddingStepper), sized(note("points"))],
                    keywords: "margin inset"),
                SettingsRow(
                    "Opacity", items: [sized(opacity, 220), sized(opacityValue, 44)],
                    keywords: "transparency translucent"),
                SettingsRow("Opacity", [blur], keywords: "transparency"),
                SettingsRow(
                    "Background", items: [sized(useBackground), sized(backgroundWell, 44)],
                    note: "For transparent.nvim and similar: shown instead of black.", keywords: "color colour"),
                SettingsRow(
                    "App icon", [iconColors],
                    keywords: "dock logo color colour theme "
                        + AppIcon.Colors.allCases.map(\.title).joined(separator: " ")),
                SettingsRow(
                    "App icon", [iconTheme],
                    note: "Shown in the Dock while PicoVim runs. Finder and Spotlight keep the standard icon.",
                    keywords: "dock logo theme mode"),
                SettingsRow(
                    "Ghostty", items: [sized(ghostty), sized(ghosttyNote, 280)], keywords: "terminal theme import"),
            ])
        let cursor = SettingsPage(
            title: "Cursor",
            rows: [
                SettingsRow("Cursor", [animate], keywords: "animation motion"),
                SettingsRow(
                    "Duration", items: [sized(note("Quick")), sized(speed, 220), sized(note("Slow"))],
                    keywords: "cursor animation speed"),
                SettingsRow(
                    "Trail", items: [sized(note("Rigid")), sized(trail, 220), sized(note("Long"))],
                    keywords: "cursor animation"),
                SettingsRow("Particles", [particles], keywords: "cursor effects animation"),
                SettingsRow("Copying", [copyShine], keywords: "yank copy animation flash highlight effect"),
                SettingsRow("Scrolling", [smoothScroll], keywords: "animation"),
                SettingsRow("Separate windows", [multigrid], keywords: "multigrid"),
                SettingsRow("Separate windows", [floatShadows], keywords: "multigrid popup"),
                SettingsRow("Separate windows", [floatBlur], keywords: "multigrid popup winblend transparency"),
                SettingsRow("Separate windows", [windowAnimations], keywords: "multigrid animation motion"),
            ], outro: "Follows guicursor shapes and blinking. Reduce Motion turns movement off.")
        let native = SettingsPage(
            title: "Native UI",
            intro: "Each surface is optional. Off, PicoVim gives its shortcut and job back to Neovim.",
            rows: surfaces.map { surface, box in
                box.target = self
                box.action = #selector(controlChanged(_:))
                return SettingsRow("", [box], note: surface.detail)
            }, outro: "Plugins you configure, such as nvim-notify, noice and fidget, always win.")
        window?.contentView = SettingsView(
            pages: [general, appearance, cursor, native], frame: NSRect(x: 0, y: 0, width: 660, height: 590))
    }

    /// Fill the font menu, keeping the choice.
    private func offer(_ families: [String]) {
        let chosen = font.titleOfSelectedItem ?? Self.systemFont
        font.removeAllItems()
        font.addItems(withTitles: [Self.systemFont] + families)
        if font.item(withTitle: chosen) == nil { font.addItem(withTitle: chosen) }
        font.selectItem(withTitle: chosen)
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
        next.shellInteractive = shellInteractive.state == .on
        shellInteractive.isEnabled = next.shellEnvironment
        next.quitWithLastWindow = quitLast.state == .on
        next.windowTabs = windowTabs.state == .on
        next.nativeSurfaces = Set(surfaces.filter { $0.1.state == .on }.map(\.0))
        next.holdToRepeat = holdToRepeat.state == .on
        next.optionKey = selected(optionMeta, Self.optionLabels, next.optionKey)
        next.fontWeight = Preferences.FontWeight(rawValue: weight.titleOfSelectedItem?.lowercased() ?? "") ?? .regular
        next.ligatures = ligatures.state == .on
        let gap = (sender as? NSStepper) === paddingStepper ? paddingStepper.doubleValue : padding.doubleValue
        next.padding = min(Preferences.paddings.upperBound, max(Preferences.paddings.lowerBound, gap.rounded()))
        padding.doubleValue = next.padding
        paddingStepper.doubleValue = next.padding
        next.opacity = (opacity.doubleValue * 100).rounded() / 100
        opacityValue.stringValue = "\(Int((next.opacity * 100).rounded()))%"
        next.blur = blur.state == .on
        blur.isEnabled = next.opacity < 1
        if useBackground.state == .on, let color = backgroundWell.color.usingColorSpace(.sRGB) {
            let rgb =
                Int((color.redComponent * 255).rounded()) << 16 | Int((color.greenComponent * 255).rounded()) << 8
                | Int((color.blueComponent * 255).rounded())
            next.background = String(format: "#%06x", rgb)
        } else {
            next.background = ""
        }
        backgroundWell.isEnabled = useBackground.state == .on
        next.cursorAnimation = animate.state == .on
        next.smoothScroll = smoothScroll.state == .on
        next.multigrid = multigrid.state == .on
        next.floatShadows = floatShadows.state == .on
        next.windowAnimations = windowAnimations.state == .on
        next.floatBlur = floatBlur.state == .on
        next.copyShine = copyShine.state == .on
        next.cursorParticles =
            ParticleMode.allCases.first { $0.title == particles.titleOfSelectedItem } ?? next.cursorParticles
        next.iconColors = iconColors.colors
        next.iconTheme = AppIcon.Theme.allCases.first { $0.title == iconTheme.titleOfSelectedItem } ?? next.iconTheme
        iconColors.theme = next.iconTheme
        next.cursorDuration = (speed.doubleValue * 1000).rounded() / 1000
        next.cursorTrail = (trail.doubleValue * 100).rounded() / 100
        speed.isEnabled = next.cursorAnimation
        trail.isEnabled = next.cursorAnimation
        guard next != preferences else { return }
        preferences = next
        updateTranslucency()
        changed(next)
    }

    private func updateTranslucency() {
        (window?.contentView as? SettingsView)?.setTranslucency(opacity: preferences.opacity, blur: preferences.blur)
        window?.invalidateShadow()
    }

    @objc private func importGhostty(_ sender: Any?) {
        guard let imported = GhosttyImport.load(), !imported.isEmpty else {
            ghosttyNote.stringValue = "No Ghostty configuration found."
            return
        }
        var next = preferences
        imported.apply(to: &next)
        var parts: [String] = []
        if let name = imported.fontName { parts.append(name) }
        if let size = imported.fontSize { parts.append("\(Int(size)) pt") }
        if let opacity = imported.opacity { parts.append("\(Int((opacity * 100).rounded()))%") }
        if let theme = imported.theme { parts.append(theme) }
        ghosttyNote.stringValue = parts.isEmpty ? "Imported." : "Imported " + parts.joined(separator: ", ") + "."
        guard next != preferences else { return }
        reload(next)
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
    package func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        controlChanged(nil)
    }
}
