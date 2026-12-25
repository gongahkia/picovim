import AppKit
import PicoVimCore
import PicoVimPresentation
import Testing
import WebKit

@testable import PicoVimMac

@MainActor
struct MarkdownPreviewTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-preview-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test(arguments: ["```lua\nfunction vim.api.x()\n```", "> quoted words on one line"])
    @MainActor func aLoneBoxFillsTheWidth(_ source: String) throws {
        let text = NSTextView(usingTextLayoutManager: false)
        let container = try #require(text.textContainer)
        let layout = try #require(text.layoutManager)
        container.widthTracksTextView = false
        container.size = CGSize(width: 400, height: 10_000)
        text.textStorage?.setAttributedString(
            MarkdownRenderer.render(MarkdownDocument(source), base: nil, width: 380).text)
        layout.ensureLayout(for: container)
        #expect(layout.usedRect(for: container).height < 80)  // one letter per line would be over 300
    }

    @Test func blocksRenderWithTheirStylesLinksAndOnlyLocalImages() throws {
        let base = try folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let picture = NSImage(size: NSSize(width: 800, height: 400), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let png = NSBitmapImageRep(data: try #require(picture.tiffRepresentation))?.representation(
            using: .png, properties: [:])
        try #require(png).write(to: base.appendingPathComponent("local.png"))
        let source = """
            # Title
            Some **bold**, *slanted*, `code` and a [link](notes.md) or [site](https://example.com).

            - item
            - [x] done

            > quoted

            ```
            let a = 1
            ```
            ***
            | A | B |
            | - | -: |
            | 1 | 2 |

            ![local](local.png) ![remote](https://example.com/x.png)
            """
        let document = MarkdownDocument(source)
        let output = MarkdownRenderer.render(document, base: base, width: 300)
        let text = output.text
        #expect(output.starts.count == document.blocks.count)
        func attribute(_ key: NSAttributedString.Key, of fragment: String) -> Any? {
            let range = (text.string as NSString).range(of: fragment)
            guard range.location != NSNotFound else { return nil }
            return text.attribute(key, at: range.location, effectiveRange: nil)
        }
        let title = try #require(attribute(.font, of: "Title") as? NSFont)
        #expect(title.pointSize == 26 && title.fontDescriptor.symbolicTraits.contains(.bold))
        #expect((attribute(.font, of: "bold") as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect((attribute(.font, of: "slanted") as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect((attribute(.font, of: "code") as? NSFont)?.isFixedPitch == true)
        // Relative links resolve against the document's folder.
        #expect((attribute(.link, of: "link") as? URL) == base.appendingPathComponent("notes.md").absoluteURL)
        #expect((attribute(.link, of: "site") as? URL)?.absoluteString == "https://example.com")
        #expect(text.string.contains("•\titem") && text.string.contains("☑\tdone"))
        // Code, the quote, the rule and the table sit in text blocks.
        let code = try #require(attribute(.paragraphStyle, of: "let a = 1") as? NSParagraphStyle)
        #expect(code.textBlocks.first?.backgroundColor != nil)
        #expect((attribute(.paragraphStyle, of: "quoted") as? NSParagraphStyle)?.textBlocks.isEmpty == false)
        let cell = try #require(attribute(.paragraphStyle, of: "2") as? NSParagraphStyle)
        #expect(cell.textBlocks.first is NSTextTableBlock && cell.alignment == .right)
        // The local image is drawn within the width; the remote one is never fetched.
        var attachments: [NSTextAttachment] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { attachments.append(attachment) }
        }
        #expect(attachments.count == 1 && (attachments.first?.bounds.width ?? 999) <= 300)
        #expect(text.string.contains("[image: remote]"))
    }

    @Test func thePreviewFollowsTheEditorsFirstLineAndHeadingLinks() throws {
        _ = NSApplication.shared
        let view = MarkdownPreviewView()
        view.frame = CGRect(x: 0, y: 0, width: 420, height: 300)
        view.layoutSubtreeIfNeeded()
        #expect(view.heading == "Preview")
        var lines: [String] = []
        for section in 1...20 {
            lines.append("## Section \(section)")
            for row in 1...8 { lines.append("Line \(row) of section \(section).\n") }
        }
        let source = lines.joined(separator: "\n")
        view.show(MarkdownSnapshot(buffer: 3, name: "/tmp/notes.md", tick: 1, text: source))
        #expect(view.heading == "Preview · notes.md" && view.scrollOffset == 0)
        // Section 10 starts on line 9 × 17 + 1 of the source.
        let tenth = source.components(separatedBy: "\n").firstIndex(of: "## Section 10")! + 1
        view.show(MarkdownSnapshot(buffer: 3, name: "/tmp/notes.md", tick: 1, text: nil, top: tenth))
        let atTenth = view.scrollOffset
        #expect(atTenth > 300)
        // Another buffer's view, without its text, is ignored.
        view.show(MarkdownSnapshot(buffer: 9, name: "/tmp/other.md", tick: 1, text: nil, top: 1))
        #expect(view.scrollOffset == atTenth)
        // A heading link scrolls the preview instead of leaving it.
        var opened: [URL] = []
        view.openLink = { opened.append($0) }
        let anchor = try #require(URL(string: "#section-2"))
        _ = view.textView(NSTextView(), clickedOnLink: anchor, at: 0)
        #expect(opened.isEmpty && view.scrollOffset < atTenth)
        _ = view.textView(NSTextView(), clickedOnLink: try #require(URL(string: "https://example.com")), at: 0)
        #expect(opened.map(\.absoluteString) == ["https://example.com"])
        #expect(MarkdownPreviewView.slug("Hello, World: 2!") == "hello-world-2")
    }
}

@MainActor
struct HTMLPreviewTests {
    @Test func anHTMLBufferShowsAsAPageAndMarkdownReplacesIt() async throws {
        let preview = MarkdownPreviewView()
        preview.frame = CGRect(x: 0, y: 0, width: 400, height: 500)
        preview.layoutSubtreeIfNeeded()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("page-\(UUID()).html").path
        preview.show(
            MarkdownSnapshot(buffer: 1, name: path, tick: 1, text: "<title>Hi</title><p>page</p>", html: true))
        #expect(preview.showsPage && preview.heading.contains("page-"))
        let deadline = Date().addingTimeInterval(10)
        while preview.pageTitle != "Hi", Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(preview.pageTitle == "Hi")
        preview.show(MarkdownSnapshot(buffer: 2, name: "", tick: 1, text: "# Back"))
        #expect(!preview.showsPage && preview.renderedText.string.contains("Back"))
    }

    @Test func onlyThePageAndItsAnchorsLoadInThePanel() {
        let page = URL(fileURLWithPath: "/w/index.html")
        let policy = { (type: WKNavigationType, url: String) in
            MarkdownPreviewView.policy(for: type, url: URL(string: url), page: page, main: true)
        }
        #expect(policy(.other, "file:///w/index.html") == .allow)
        #expect(policy(.linkActivated, "file:///w/index.html#usage") == .allow)
        #expect(policy(.linkActivated, "https://example.com") == .cancel)
        #expect(policy(.linkActivated, "file:///w/other.html") == .cancel)
        #expect(policy(.formSubmitted, "file:///w/index.html") == .cancel)
        #expect(policy(.other, "https://tracker.example") == .cancel)
        // Frames inside the page load as the page asks.
        #expect(
            MarkdownPreviewView.policy(for: .other, url: URL(string: "https://x"), page: page, main: false) == .allow)
    }
}
