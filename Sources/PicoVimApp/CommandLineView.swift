import AppKit
import PicoVimCore
import PicoVimPresentation

/// Neovim's command line drawn natively near the top of the window, as
/// `ext_cmdline` describes it: `:` commands, `/` and `?` searches, `input()`
/// prompts and nested levels. It never takes the keyboard: keys still go to
/// Neovim, so history, completion, mappings, incremental search and
/// `inccommand` previews behave as usual. The 'wildmenu' stays Neovim's.
@MainActor
final class CommandLineView: NSView {
    static let height: CGFloat = 40

    private let kind = NSTextField(labelWithString: "")
    private var text = NSAttributedString()
    private var block: [NSAttributedString] = []
    private var caret = 0
    /// The typed text, and where it starts in `text`.
    private var typed = (text: "", start: 0)
    private var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private var caretColor = NSColor.labelColor

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        shadowed(self)
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        kind.font = .systemFont(ofSize: 12, weight: .semibold)
        kind.textColor = .secondaryLabelColor
        kind.alignment = .right
        addSubview(kind)
        setAccessibilityElement(true)
        setAccessibilityRole(.textField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// What the label at the left says for each kind of command line.
    static func label(_ line: NeovimCommandLine) -> String {
        if !line.prompt.isEmpty { return "" }
        switch line.firstCharacter {
        case ":": return "Command"
        case "/": return "Search ↓"
        case "?": return "Search ↑"
        case "=": return "Expression"
        case "@": return "Input"
        case ">": return "Debug"
        case "-", "": return ""
        default: return line.firstCharacter
        }
    }

    /// How many rows of context (`cmdline_block_show`) sit above the line.
    var rows: Int { 1 + block.count }

    func show(_ line: NeovimCommandLine, block lines: [[StyledChunk]], palette: Palette, font: NSFont) {
        self.font = font
        let attributes = { (chunk: StyledChunk) -> [NSAttributedString.Key: Any] in
            let style = palette[chunk.highlight]
            var result: [NSAttributedString.Key: Any] = [
                .font: style.bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font,
                .foregroundColor: Self.color(style.foreground),
            ]
            if style.italic { result[.obliqueness] = 0.15 }
            if style.underline != .none { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            return result
        }
        func render(_ chunks: [StyledChunk]) -> NSMutableAttributedString {
            let out = NSMutableAttributedString()
            for chunk in chunks { out.append(NSAttributedString(string: chunk.text, attributes: attributes(chunk))) }
            return out
        }
        let normal: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: Self.color(palette.normal.foreground),
        ]
        caretColor = Self.color(palette.normal.foreground)
        layer?.backgroundColor = Self.color(palette.normal.background).cgColor
        layer?.borderColor = caretColor.withAlphaComponent(0.3).cgColor
        kind.textColor = caretColor.withAlphaComponent(0.55)
        let out = NSMutableAttributedString()
        // An input() prompt or a single-character kind without a label is shown inline.
        let label = Self.label(line)
        if !line.prompt.isEmpty {
            out.append(
                NSAttributedString(
                    string: line.prompt,
                    attributes: normal.merging([.foregroundColor: caretColor.withAlphaComponent(0.7)]) { $1 }))
        } else if label.isEmpty && !line.firstCharacter.isEmpty {
            out.append(NSAttributedString(string: line.firstCharacter, attributes: normal))
        }
        out.append(NSAttributedString(string: String(repeating: " ", count: min(line.indent, 200)), attributes: normal))
        let before = out.length
        var content = render(line.content)
        if let special = line.special {
            let at = (String(line.text.prefix(line.cursorCharacters)) as NSString).length
            let mark = NSAttributedString(
                string: special.text, attributes: normal.merging([.foregroundColor: NSColor.systemOrange]) { $1 })
            if special.shift || at >= content.length {
                content.insert(mark, at: min(at, content.length))
            } else {
                content.replaceCharacters(in: NSRange(location: at, length: 1), with: mark)
            }
        }
        if content.length == 0 { content = NSMutableAttributedString(string: "", attributes: normal) }
        out.append(content)
        text = out
        typed = (line.text, before)
        caret = before + (String(line.text.prefix(line.cursorCharacters)) as NSString).length
        block = lines.suffix(8).map { render($0) }
        kind.stringValue = label
        setAccessibilityLabel(label.isEmpty ? (line.prompt.isEmpty ? "Command line" : line.prompt) : label)
        setAccessibilityValue(line.text)
        needsLayout = true
        needsDisplay = true
    }

    static func color(_ rgb: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private var labelWidth: CGFloat { kind.stringValue.isEmpty ? 0 : 84 }
    private var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 4 }

    /// The height this view wants for its line and any context block.
    var preferredHeight: CGFloat { max(Self.height, CGFloat(rows) * lineHeight + 18) }

    private var caretX: CGFloat { x(of: caret) }
    private func x(of index: Int) -> CGFloat {
        text.attributedSubstring(from: NSRange(location: 0, length: min(index, text.length))).size().width
    }
    private var textLeft: CGFloat { 16 + labelWidth }
    /// How far a long line is scrolled so the caret stays visible.
    private var shift: CGFloat { max(0, caretX - (bounds.width - textLeft - 16) + 12) }

    /// Where the typed text's byte `offset` is, for a menu below the field.
    func anchor(byte offset: Int) -> CGRect {
        let before = String(decoding: typed.text.utf8.prefix(max(0, offset)), as: UTF8.self) as NSString
        let x = textLeft - shift + x(of: typed.start + before.length)
        return CGRect(x: min(max(textLeft, x), bounds.width - 16), y: 0, width: 1, height: bounds.height)
    }

    override func layout() {
        super.layout()
        kind.frame = CGRect(x: 8, y: bounds.height - 9 - lineHeight + 3, width: labelWidth - 8, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let left = textLeft
        var y: CGFloat = 9
        for line in block {
            line.draw(at: CGPoint(x: left, y: y))
            y += lineHeight
        }
        let room = bounds.width - left - 16
        let caretX = caretX
        let shift = shift
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: CGRect(x: left, y: y - 2, width: room, height: lineHeight + 4)).addClip()
        text.draw(at: CGPoint(x: left - shift, y: y))
        caretColor.setFill()
        CGRect(x: left - shift + caretX, y: y + 1, width: 2, height: lineHeight - 4).fill()
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}
