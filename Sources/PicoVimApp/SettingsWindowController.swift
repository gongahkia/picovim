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
    private let floatShadows = NSButton(
        checkboxWithTitle: "Shadows under floating windows (with separate windows)", target: nil, action: nil)
    private let floatBlur = NSButton(
        checkboxWithTitle: "Blur behind see-through floats (with separate windows)", target: nil, action: nil)
    private let windowAnimations = NSButton(
        checkboxWithTitle: "Animate splits opening, closing and resizing (with separate windows)", target: nil,
        action: nil)
    private let speed = NSSlider(value: 0.12, minValue: 0.04, maxValue: 0.4, target: nil, action: nil)
    private let trail = NSSlider(value: 0.7, minValue: 0, maxValue: 1, target: nil, action: nil)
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

    init(_ preferences: Preferences, changed: @escaping (Preferences) -> Void) {
        self.preferences = preferences
        self.changed = changed
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 380), styleMask: [.titled, .closable],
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
        particles.selectItem(withTitle: preferences.cursorParticles.title)
        speed.doubleValue = preferences.cursorDuration
        trail.doubleValue = preferences.cursorTrail
        speed.isEnabled = preferences.cursorAnimation
        trail.isEnabled = preferences.cursorAnimation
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
            (optionMeta, Preferences.OptionKey.allCases.compactMap { Self.optionLabels[$0] }),
            (particles, ParticleMode.allCases.map(\.title)),
        ] {
            popup.addItems(withTitles: labels)
        }
        neovim.placeholderString = "Automatic: PATH, Homebrew, ~/.local/bin"
        neovim.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseNeovim(_:)))
        weight.addItems(withTitles: Preferences.FontWeight.allCases.map { $0.rawValue.capitalized })
        padding.formatter = {
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: Preferences.paddings.lowerBound)
            formatter.maximum = NSNumber(value: Preferences.paddings.upperBound)
            formatter.maximumFractionDigits = 0
            return formatter
        }()
        padding.widthAnchor.constraint(equalToConstant: 44).isActive = true
        paddingStepper.minValue = Preferences.paddings.lowerBound
        paddingStepper.maxValue = Preferences.paddings.upperBound
        paddingStepper.increment = 1
        for slider in [opacity, speed, trail] {
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        }
        opacityValue.widthAnchor.constraint(equalToConstant: 44).isActive = true
        backgroundWell.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let ghostty = NSButton(title: "Import from Ghostty", target: self, action: #selector(importGhostty(_:)))
        for control in [
            font, tabs, commandKeys, openFiles, shell, shellInteractive, quitLast, windowTabs, holdToRepeat,
            sizeStepper,
            optionMeta,
            weight,
            ligatures,
            padding,
            paddingStepper, opacity, blur, useBackground, backgroundWell, animate, smoothScroll, multigrid,
            floatShadows, floatBlur, windowAnimations, particles,
            speed,
            trail,
        ] as [NSControl] {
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
        func grid(_ rows: [[NSView]]) -> NSView {
            let grid = NSGridView(views: rows)
            grid.rowSpacing = 8
            grid.columnSpacing = 10
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            grid.translatesAutoresizingMaskIntoConstraints = false
            let content = NSView()
            content.addSubview(grid)
            NSLayoutConstraint.activate([
                grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
                grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
                grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
                grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            ])
            return content
        }
        let empty = NSGridCell.emptyContentView
        let general = grid([
            [label("Tabs:"), tabs],
            [label("Command keys:"), commandKeys],
            [label("Option key:"), optionMeta],
            [label("Neovim:"), row(neovim, choose)],
            [empty, note("PICOVIM_NVIM and PICOVIM_COMMAND_KEYS override these.")],
            [label("Environment:"), shell],
            [empty, shellInteractive],
            [
                empty,
                note(
                    "Applies when PicoVim starts from Finder or the Dock. Without .zshrc the shell starts in milliseconds; keep it if PATH is set there."
                ),
            ],
            [label("Open files in:"), openFiles],
            [label("Windows:"), quitLast],
            [empty, windowTabs],
            [label("Keys:"), holdToRepeat],
            [empty, note("Tab, Neovim and environment changes apply to new windows.")],
        ])
        ghosttyNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        ghosttyNote.textColor = .secondaryLabelColor
        let appearance = grid([
            [label("Font:"), row(font, size, sizeStepper)],
            [label("Weight:"), weight],
            [empty, ligatures],
            [empty, note("Your guifont option takes priority. ⌘+ and ⌘− zoom one window.")],
            [label("Padding:"), row(padding, paddingStepper, note("points"))],
            [label("Opacity:"), row(opacity, opacityValue)],
            [empty, blur],
            [label("Background:"), row(useBackground, backgroundWell)],
            [empty, note("For transparent.nvim and similar: shown instead of black.")],
            [empty, row(ghostty, ghosttyNote)],
        ])
        let cursor = grid([
            [label("Cursor:"), animate],
            [label("Duration:"), row(note("Quick"), speed, note("Slow"))],
            [label("Trail:"), row(note("Rigid"), trail, note("Long"))],
            [label("Particles:"), particles],
            [label("Scrolling:"), smoothScroll],
            [label("Windows:"), multigrid],
            [empty, floatShadows],
            [empty, floatBlur],
            [empty, windowAnimations],
            [empty, note("Follows guicursor shapes and blinking. Reduce Motion turns movement off.")],
        ])
        var nativeRows: [[NSView]] = [
            [empty, note("Each surface is optional. Off, PicoVim gives its shortcut and job back to Neovim.")]
        ]
        for (surface, box) in surfaces {
            box.target = self
            box.action = #selector(controlChanged(_:))
            nativeRows.append([empty, box])
            nativeRows.append([empty, note(surface.detail)])
        }
        nativeRows.append([empty, note("Plugins you configure, such as nvim-notify, noice and fidget, always win.")])
        let native = grid(nativeRows)
        let tabsView = NSTabView()
        for (title, view) in [
            ("General", general), ("Appearance", appearance), ("Cursor", cursor), ("Native UI", native),
        ] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = view
            tabsView.addTabViewItem(item)
        }
        tabsView.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(tabsView)
        NSLayoutConstraint.activate([
            tabsView.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            tabsView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            tabsView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            tabsView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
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
        next.cursorParticles =
            ParticleMode.allCases.first { $0.title == particles.titleOfSelectedItem } ?? next.cursorParticles
        next.cursorDuration = (speed.doubleValue * 1000).rounded() / 1000
        next.cursorTrail = (trail.doubleValue * 100).rounded() / 100
        speed.isEnabled = next.cursorAnimation
        trail.isEnabled = next.cursorAnimation
        guard next != preferences else { return }
        preferences = next
        changed(next)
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
    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
        controlChanged(nil)
    }
}
