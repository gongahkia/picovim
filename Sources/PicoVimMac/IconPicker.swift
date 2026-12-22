import AppKit
import PicoVimPresentation

extension AppIcon {
    @MainActor
    package func image(side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context, size: rect.width)
            return true
        }
    }
}

/// The app icon's colour sets as a row of small icons, drawn in the light or
/// dark version in use.
@MainActor
final class IconPicker: NSControl {
    var colors = AppIcon.Colors.ocean { didSet { refresh() } }
    var theme = AppIcon.Theme.automatic { didSet { refresh() } }
    let buttons: [NSButton]
    static let side: CGFloat = 50

    override init(frame: NSRect) {
        buttons = AppIcon.Colors.allCases.map { colors in
            let button = NSButton(title: colors.title, target: nil, action: nil)
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.toolTip = colors.title
            button.setAccessibilityLabel("\(colors.title) app icon")
            button.wantsLayer = true
            button.layer?.cornerRadius = 10
            return button
        }
        super.init(frame: frame)
        for (index, button) in buttons.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(choose(_:))
            button.frame = CGRect(x: CGFloat(index) * (Self.side + 4), y: 0, width: Self.side, height: Self.side)
            addSubview(button)
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(buttons.count) * (Self.side + 4) - 4, height: Self.side)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    private func refresh() {
        let system = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for (button, set) in zip(buttons, AppIcon.Colors.allCases) {
            button.image = AppIcon(colors: set, dark: theme.isDark(system: system)).image(side: Self.side - 6)
            button.setAccessibilityValue(set == colors ? "selected" : "")
            effectiveAppearance.performAsCurrentDrawingAppearance {
                button.layer?.backgroundColor =
                    set == colors ? NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor : nil
            }
        }
    }

    @objc private func choose(_ sender: NSButton) {
        colors = AppIcon.Colors.allCases[sender.tag]
        sendAction(action, to: target)
    }
}
