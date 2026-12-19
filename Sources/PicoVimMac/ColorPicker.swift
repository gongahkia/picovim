import AppKit
import PicoVimCore

/// Edits one colour in a buffer with the shared Mac colour panel. Every
/// change in the panel is written back over the colour's text in the
/// text's own style. The first write starts an undo step and the rest join
/// it, so one `u` undoes the whole pick. Writes go one at a time, and only
/// the latest pick waits. If the text changes under it, editing stops.
@MainActor
package final class ColorPicker: NSObject {
    /// Writes `replacement` over `expected` at the swatch; false if the text
    /// there is no longer `expected`.
    package var write: (_ swatch: ColorSwatch, _ expected: String, _ replacement: String, _ join: Bool) async -> Bool =
        {
            _, _, _, _ in false
        }

    package private(set) var swatch: ColorSwatch?
    package private(set) var current = ""
    private var edited = false
    private var writing = false
    private var pending: (rgb: Int, alpha: Double)?

    package override init() {}

    /// Starts editing `swatch` without showing the panel, for tests.
    package func begin(_ swatch: ColorSwatch) {
        self.swatch = swatch
        current = swatch.text
        edited = false
        pending = nil
    }

    package func edit(_ swatch: ColorSwatch) {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        begin(swatch)
        panel.showsAlpha = swatch.hasAlpha
        panel.isContinuous = true
        if let rgb = swatch.rgb {
            panel.color = NSColor(
                srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: CGFloat(swatch.alpha))
        }
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        following = true
        ColorPicker.owner = self
        panel.orderFront(nil)
    }

    /// Stops following the panel, as when the window closes.
    package func stop() {
        // Another window's picker may have taken the panel since.
        if following, ColorPicker.owner === self, NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.setTarget(nil)
            NSColorPanel.shared.setAction(nil)
        }
        following = false
        swatch = nil
        pending = nil
    }

    /// The picker the shared panel reports to now.
    private static weak var owner: ColorPicker?
    private var following = false

    @objc private func changed(_ panel: NSColorPanel) {
        guard swatch != nil, let color = panel.color.usingColorSpace(.sRGB) else { return }
        pick(color)
    }

    /// Takes a picked colour as the panel would send it.
    package func pick(_ color: NSColor) {
        guard swatch != nil, let color = color.usingColorSpace(.sRGB) else { return }
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        pending = (
            byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent),
            Double(color.alphaComponent)
        )
        flush()
    }

    private func flush() {
        guard !writing, let swatch, let picked = pending else { return }
        pending = nil
        let replacement = swatch.replacement(rgb: picked.rgb, alpha: picked.alpha)
        guard replacement != current else { return }
        writing = true
        let expected = current
        let join = edited
        Task { @MainActor [weak self] in
            guard let self else { return }
            let written = await self.write(swatch, expected, replacement, join)
            self.writing = false
            guard self.swatch == swatch else { return }
            if written {
                self.current = replacement
                self.edited = true
                self.flush()
            } else {
                self.stop()
            }
        }
    }

    /// Whether a write is under way or waiting, for tests.
    package var busy: Bool { writing || pending != nil }
}
