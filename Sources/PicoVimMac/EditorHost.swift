import AppKit
import PicoVimCore
import PicoVimPresentation

/// The workspace strip consumes actual viewport height. Its visibility follows
/// the negotiated tabline capability, never the text of a screen row. With one
/// workspace it stays hidden, as Neovim's own tabline does by default.
@MainActor
package final class EditorHost: NSView {
    private let editor: EditorView
    private let fileTabs: Bool
    private let bar = TabStrip()
    private var projection: WorkspaceProjection?
    /// Beside the text in Zen mode.
    private let margins = [NSView(), NSView(), NSView(), NSView()]

    /// Shows the editor alone and centred, without the bar or file strips.
    package var zen: ZenMode? {
        didSet {
            guard zen != oldValue else { return }
            update(projection)
            for margin in margins { margin.isHidden = zen == nil }
        }
    }

    package init(editor: EditorView, fileTabs: Bool = false) {
        self.editor = editor
        self.fileTabs = fileTabs
        super.init(frame: editor.frame)
        addSubview(editor)
        for margin in margins {
            margin.wantsLayer = true
            margin.isHidden = true
            addSubview(margin)
        }
        bar.isHidden = true
        bar.submit = { [weak editor] action in editor?.workspaceAction(action) }
        addSubview(bar)
        editor.workspaceBarTarget = { [weak self] point, highlight in
            guard let self, !self.bar.isHidden, let point,
                self.bar.frame.contains(self.convert(point, from: nil))
            else {
                self?.bar.dropHighlighted = false
                return false
            }
            self.bar.dropHighlighted = highlight
            return true
        }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { return nil }

    package override var isFlipped: Bool { true }

    /// The workspace bar's background, from the editor.
    package var canvas: CGColor? {
        didSet {
            bar.canvas = canvas.flatMap(NSColor.init(cgColor:))
            for margin in margins { margin.layer?.backgroundColor = canvas }
        }
    }

    package func update(_ projection: WorkspaceProjection?) {
        self.projection = projection
        bar.isHidden = zen != nil || (projection?.tabs.count ?? 0) < 2
        bar.update(projection)
        if fileTabs { editor.updateFiles(zen == nil ? projection : nil) }
        needsLayout = true
    }

    package override func layout() {
        super.layout()
        if let zen {
            let frame = editor.centered(zen, in: bounds)
            editor.frame = frame
            margins[0].frame = CGRect(x: 0, y: 0, width: frame.minX, height: bounds.height)
            margins[1].frame = CGRect(
                x: frame.maxX, y: 0, width: max(0, bounds.width - frame.maxX), height: bounds.height)
            margins[2].frame = CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.minY)
            margins[3].frame = CGRect(
                x: frame.minX, y: frame.maxY, width: frame.width, height: max(0, bounds.height - frame.maxY))
            return
        }
        let height: CGFloat = bar.isHidden ? 0 : 30
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        editor.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
    }
}
