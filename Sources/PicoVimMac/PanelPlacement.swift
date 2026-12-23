import AppKit

/// Where the palette and the other panels open: the centre of the window.
package enum PanelPlacement {
    /// Clear of the title bar and tabs above, and as much below.
    package static let margin: CGFloat = 52

    /// `top` is the lowest edge of anything the panel must stay under. A
    /// panel too tall for the window shrinks, down to `minimum`.
    package static func frame(_ size: CGSize, minimum: CGSize, in bounds: CGRect, top: CGFloat = margin) -> CGRect {
        let top = max(margin, top)
        let width = min(size.width, max(minimum.width, bounds.width - 48))
        let height = min(size.height, max(minimum.height, bounds.height - top - margin))
        return CGRect(
            x: ((bounds.width - width) / 2).rounded(), y: max(top, ((bounds.height - height) / 2).rounded()),
            width: width, height: height)
    }

    /// The command line's field: centred while it is one line, `line` high.
    /// A longer command grows downwards, then up once it nears the bottom.
    package static func commandLine(height: CGFloat, line: CGFloat, in bounds: CGRect, top: CGFloat) -> CGRect {
        let width = min(720, max(240, bounds.width - 96))
        let centred = ((bounds.height - line) / 2).rounded()
        return CGRect(
            x: ((bounds.width - width) / 2).rounded(), y: max(top, min(centred, bounds.height - height - margin)),
            width: width, height: height)
    }

    /// Stays centred as the window is resized.
    package static let resizing: NSView.AutoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
}
