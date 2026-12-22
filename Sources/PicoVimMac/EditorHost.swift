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

    package init(editor: EditorView, fileTabs: Bool = false) {
        self.editor = editor
        self.fileTabs = fileTabs
        super.init(frame: editor.frame)
        addSubview(editor)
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
        didSet { bar.canvas = canvas.flatMap(NSColor.init(cgColor:)) }
    }

    package func update(_ projection: WorkspaceProjection?) {
        bar.isHidden = (projection?.tabs.count ?? 0) < 2
        bar.update(projection)
        if fileTabs { editor.updateFiles(projection) }
        needsLayout = true
    }

    package override func layout() {
        super.layout()
        let height: CGFloat = bar.isHidden ? 0 : 30
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        editor.frame = CGRect(x: 0, y: height, width: bounds.width, height: max(0, bounds.height - height))
    }
}
