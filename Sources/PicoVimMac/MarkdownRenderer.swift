import AppKit
import PicoVimPresentation

/// Turns Markdown blocks into styled text for the preview: TextKit 1 text
/// blocks for code, quotes, rules and tables, and Foundation's inline
/// Markdown for emphasis, code, links and images. Only local images load;
/// remote ones show their description, so previewing never fetches anything.
@MainActor
package enum MarkdownRenderer {
    package struct Output {
        package let text: NSAttributedString
        /// Where each block of the document starts in `text`.
        package let starts: [Int]
    }

    package static let bodySize: CGFloat = 14

    /// `base` is the document's folder, for relative links and images; `width`
    /// limits how wide images are drawn.
    package static func render(
        _ document: MarkdownDocument, base: URL?, width: CGFloat, truncated: Bool = false
    ) -> Output {
        // A folder, so `notes.md` resolves inside it rather than beside it.
        let base = base.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        let out = NSMutableAttributedString()
        var starts: [Int] = []
        let body = NSFont.systemFont(ofSize: bodySize)
        for (index, block) in document.blocks.enumerated() {
            starts.append(out.length)
            let first = index == 0
            switch block.kind {
            case .heading(let level):
                let sizes: [CGFloat] = [26, 21, 17, 15, 14, 13]
                let font = NSFont.systemFont(ofSize: sizes[min(5, max(0, level - 1))], weight: .bold)
                let style = paragraph(before: first ? 0 : (level <= 2 ? 18 : 12), after: 6)
                out.append(line(inline(block.text, font: font, color: .labelColor, base: base, width: width), style))
            case .paragraph:
                out.append(
                    line(
                        inline(block.text, font: body, color: .labelColor, base: base, width: width),
                        paragraph(after: 10)))
            case .item(let depth, let number, let checked):
                let indent = CGFloat(depth) * 18
                let marker: String
                if let checked {
                    marker = checked ? "☑" : "☐"
                } else if let number {
                    marker = "\(number)."
                } else {
                    marker = ["•", "◦", "▪"][depth % 3]
                }
                let style = paragraph(after: 4)
                style.firstLineHeadIndent = indent
                style.headIndent = indent + 22
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 22)]
                let text = NSMutableAttributedString(
                    string: marker + "\t",
                    attributes: [
                        .font: number == nil && checked == nil
                            ? body
                            : NSFont.monospacedDigitSystemFont(
                                ofSize: bodySize, weight: .regular),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ])
                let content = inline(block.text, font: body, color: .labelColor, base: base, width: width)
                if checked == true {
                    content.addAttributes(
                        [.foregroundColor: NSColor.secondaryLabelColor],
                        range: NSRange(location: 0, length: content.length))
                }
                text.append(content)
                // The list's end gets the space of a paragraph.
                if !nextIsItem(document, after: index) { style.paragraphSpacing = 10 }
                out.append(line(text, style))
            case .quote:
                let box = NSTextBlock()
                box.setContentWidth(100, type: .percentageValueType)  // else it can shrink to one letter
                box.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                box.setBorderColor(NSColor.tertiaryLabelColor, for: .minX)
                box.setWidth(12, type: .absoluteValueType, for: .padding, edge: .minX)
                box.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minY)
                box.setWidth(2, type: .absoluteValueType, for: .padding, edge: .maxY)
                box.setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)
                let paragraphs = block.text.components(separatedBy: "\n\n")
                for (part, text) in paragraphs.enumerated() {
                    let style = paragraph(after: part == paragraphs.count - 1 ? 0 : 6)
                    style.textBlocks = [box]
                    out.append(
                        line(inline(text, font: body, color: .secondaryLabelColor, base: base, width: width), style))
                }
            case .code:
                let box = NSTextBlock()
                box.setContentWidth(100, type: .percentageValueType)  // else it can shrink to one letter
                box.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06)
                box.setWidth(10, type: .absoluteValueType, for: .padding)
                box.setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)
                let style = paragraph(after: 0)
                style.textBlocks = [box]
                style.lineHeightMultiple = 1.1
                // One paragraph, so the background is one box.
                let text = block.text.isEmpty ? " " : block.text.replacingOccurrences(of: "\n", with: "\u{2028}")
                out.append(
                    line(
                        NSMutableAttributedString(
                            string: text,
                            attributes: [
                                .font: NSFont.monospacedSystemFont(ofSize: bodySize - 1.5, weight: .regular),
                                .foregroundColor: NSColor.labelColor,
                            ]), style))
            case .rule:
                let box = NSTextBlock()
                box.setContentWidth(100, type: .percentageValueType)  // else it can shrink to one letter
                box.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                box.setBorderColor(NSColor.separatorColor, for: .maxY)
                box.setWidth(12, type: .absoluteValueType, for: .margin, edge: .maxY)
                box.setWidth(4, type: .absoluteValueType, for: .margin, edge: .minY)
                let style = paragraph(after: 0)
                style.textBlocks = [box]
                out.append(
                    line(
                        NSMutableAttributedString(
                            string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 2)]), style))
            case .table(let header, let alignments, let rows):
                let table = NSTextTable()
                table.numberOfColumns = max(1, header.count)
                table.collapsesBorders = true
                table.setWidth(12, type: .absoluteValueType, for: .margin, edge: .maxY)
                for (row, cells) in ([header] + rows).enumerated() {
                    for (column, cell) in cells.enumerated() where column < table.numberOfColumns {
                        let block = NSTextTableBlock(
                            table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                        block.setWidth(0.5, type: .absoluteValueType, for: .border)
                        block.setBorderColor(NSColor.separatorColor)
                        block.setWidth(5, type: .absoluteValueType, for: .padding)
                        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
                        block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)
                        if row == 0 { block.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05) }
                        let style = paragraph(after: 0)
                        style.textBlocks = [block]
                        switch column < alignments.count ? alignments[column] : .left {
                        case .left: style.alignment = .left
                        case .center: style.alignment = .center
                        case .right: style.alignment = .right
                        }
                        let font = row == 0 ? NSFont.systemFont(ofSize: bodySize, weight: .semibold) : body
                        out.append(line(inline(cell, font: font, color: .labelColor, base: base, width: width), style))
                    }
                }
            }
        }
        if truncated {
            out.append(
                line(
                    NSMutableAttributedString(
                        string: "Showing the first 20 000 lines.",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor,
                        ]), paragraph(before: 12, after: 0)))
        }
        return Output(text: out, starts: starts)
    }

    /// Emphasis, strong, code, strikethrough, links and images in one block's text.
    package static func inline(
        _ text: String, font: NSFont, color: NSColor, base: URL?, width: CGFloat
    ) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options, baseURL: base) else {
            return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            if let source = run.imageURL {
                out.append(image(source, description: piece, font: font, width: width))
                continue
            }
            var runFont = font
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask)
                }
                if intent.contains(.code) {
                    runFont = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                    attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            if let link = run.link {
                attributes[.link] = link.absoluteURL
            }
            attributes[.font] = runFont
            out.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return out
    }

    /// A local image scaled to fit, or its description for anything else.
    private static func image(_ source: URL, description: String, font: NSFont, width: CGFloat) -> NSAttributedString {
        let url = source.absoluteURL
        if url.isFileURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000_000,
            let picture = NSImage(contentsOf: url), picture.size.width > 0
        {
            let attachment = NSTextAttachment()
            attachment.image = picture
            let scale = min(1, max(40, width - 8) / picture.size.width)
            attachment.bounds = CGRect(
                x: 0, y: 0, width: picture.size.width * scale, height: picture.size.height * scale)
            let text = NSMutableAttributedString(attachment: attachment)
            text.addAttribute(.toolTip, value: description, range: NSRange(location: 0, length: text.length))
            return text
        }
        let label = description.isEmpty ? url.lastPathComponent : description
        return NSAttributedString(
            string: "[image: \(label)]",
            attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor, .toolTip: url.absoluteString])
    }

    private static func paragraph(before: CGFloat = 0, after: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.lineHeightMultiple = 1.18
        return style
    }

    private static func line(_ text: NSMutableAttributedString, _ style: NSParagraphStyle) -> NSAttributedString {
        text.append(NSAttributedString(string: "\n"))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    private static func nextIsItem(_ document: MarkdownDocument, after index: Int) -> Bool {
        guard index + 1 < document.blocks.count else { return false }
        if case .item = document.blocks[index + 1].kind { return true }
        return false
    }
}
