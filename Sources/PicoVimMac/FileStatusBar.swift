import AppKit
import PicoVimCore
import PicoVimPresentation

/// Encoding, line endings, indent and language at the right end of a split's
/// file strip. Each part opens a menu that changes that setting for the
/// split's buffer, through Neovim.
@MainActor
final class FileStatusBar: NSView {
    var changed: (FileStatusChange) -> Void = { _ in }
    private(set) var status: FileStatus?
    private var modified = false
    private var parts: [NSButton] = []
    private static let font = NSFont.systemFont(ofSize: 11)

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("File status")
        parts = ["Encoding", "Line Endings", "Indentation", "Language"].enumerated().map { index, name in
            let button = NSButton(title: "", target: self, action: #selector(open(_:)))
            button.isBordered = false
            button.font = Self.font
            button.contentTintColor = .secondaryLabelColor
            button.tag = index
            button.toolTip = name
            addSubview(button)
            return button
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { return nil }

    func show(_ status: FileStatus?, modified: Bool) {
        self.modified = modified
        guard status != self.status else { return }
        self.status = status
        guard let status else { return }
        let titles = [
            FileStatusLabels.encoding(status), FileStatusLabels.format(status), FileStatusLabels.indent(status),
            FileStatusLabels.language(status.language),
        ]
        for (button, title) in zip(parts, titles) {
            button.title = title
            button.setAccessibilityLabel("\(button.toolTip ?? ""): \(title)")
        }
        needsLayout = true
    }

    private func width(_ button: NSButton) -> CGFloat {
        ceil((button.title as NSString).size(withAttributes: [.font: Self.font]).width) + 12
    }

    /// The width it needs; the language goes first and the encoding last
    /// when `room` is short.
    func idealWidth(room: CGFloat) -> CGFloat {
        guard status != nil else { return 0 }
        var total: CGFloat = 8
        for button in parts.reversed() {
            let next = width(button)
            if total + next > room { break }
            total += next
        }
        return total > 8 ? total : 0
    }

    override func layout() {
        super.layout()
        var x = bounds.width
        for button in parts.reversed() {
            let width = width(button)
            button.isHidden = x - width < 4
            x -= width
            button.frame = CGRect(x: x, y: (bounds.height - 18) / 2, width: width, height: 18)
        }
    }

    private let menus = FileStatusMenus()

    @objc private func open(_ sender: NSButton) {
        guard let status, let part = FileStatusMenus.Part(rawValue: sender.tag) else { return }
        menus.changed = { [weak self] in self?.changed($0) }
        let menu = menus.menu(part, status: status, modified: modified)
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }
}

/// The menus behind each part of a file's status: encoding, line endings,
/// indentation and language. Shared by the file strip and the native
/// status bar. Keep the instance alive while its menu is open.
@MainActor
final class FileStatusMenus: NSObject {
    enum Part: Int {
        case encoding, lineEndings, indentation, language
    }

    var changed: (FileStatusChange) -> Void = { _ in }
    private var modified = false

    func menu(_ part: Part, status: FileStatus, modified: Bool) -> NSMenu {
        self.modified = modified
        let menu = NSMenu()
        switch part {
        case .encoding: encodingMenu(menu, status)
        case .lineEndings:
            for format in FileStatusLabels.formats {
                add(menu, format.title, .format(format.name), on: status.format == format.name)
            }
        case .indentation:
            add(menu, "Indent Using Spaces", .indent(spaces: true, width: status.width), on: status.spaces)
            add(menu, "Indent Using Tabs", .indent(spaces: false, width: status.width), on: !status.spaces)
            menu.addItem(.separator())
            for width in FileStatusLabels.widths {
                add(menu, "Width: \(width)", .indent(spaces: status.spaces, width: width), on: status.width == width)
            }
        case .language: languageMenu(menu, status)
        }
        return menu
    }

    private func encodingMenu(_ menu: NSMenu, _ status: FileStatus) {
        let header = NSMenuItem(title: "Save with Encoding", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for encoding in FileStatusLabels.encodings {
            add(menu, encoding.title, .saveEncoding(encoding.name), on: status.encoding.lowercased() == encoding.name)
        }
        if status.encoding.lowercased().hasPrefix("utf") {
            add(menu, "Byte Order Mark", .byteOrderMark(!status.byteOrderMark), on: status.byteOrderMark)
        }
        menu.addItem(.separator())
        let reopen = NSMenuItem(title: "Reopen with Encoding", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for encoding in FileStatusLabels.encodings {
            add(submenu, encoding.title, .reopenEncoding(encoding.name), on: false).isEnabled = !modified
        }
        submenu.autoenablesItems = false
        reopen.submenu = submenu
        if modified { reopen.toolTip = "Save or undo the changes first" }
        menu.addItem(reopen)
    }

    private func languageMenu(_ menu: NSMenu, _ status: FileStatus) {
        add(menu, "Auto Detect", .detectLanguage, on: false)
        add(menu, "Other…", .chooseLanguage, on: false)
        menu.addItem(.separator())
        var names = FileStatusLabels.languages
        if !status.language.isEmpty, !names.contains(status.language) { names.insert(status.language, at: 0) }
        for name in names {
            add(menu, FileStatusLabels.language(name), .language(name), on: status.language == name)
        }
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ change: FileStatusChange, on: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ChangeBox(change)
        item.state = on ? .on : .off
        menu.addItem(item)
        return item
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ChangeBox else { return }
        changed(box.change)
    }

    private final class ChangeBox: NSObject {
        let change: FileStatusChange
        init(_ change: FileStatusChange) { self.change = change }
    }
}
