import PicoVimCore

/// The words a file strip shows for a file's status, and its menus' choices.
package enum FileStatusLabels {
    /// Encodings offered, Neovim's name first.
    package static let encodings: [(name: String, title: String)] = [
        ("utf-8", "UTF-8"), ("utf-16le", "UTF-16 LE"), ("utf-16", "UTF-16 BE"), ("latin1", "Western (ISO 8859-1)"),
        ("cp1252", "Western (Windows 1252)"), ("iso-8859-15", "Western (ISO 8859-15)"), ("koi8-r", "Cyrillic (KOI8-R)"),
        ("cp1251", "Cyrillic (Windows 1251)"), ("sjis", "Japanese (Shift JIS)"), ("euc-jp", "Japanese (EUC-JP)"),
        ("cp936", "Chinese (GBK)"), ("big5", "Chinese (Big5)"), ("euc-kr", "Korean (EUC-KR)"),
    ]

    package static let formats: [(name: String, title: String)] = [
        ("unix", "LF (macOS and Unix)"), ("dos", "CRLF (Windows)"), ("mac", "CR (Classic Mac OS)"),
    ]

    package static let widths = [1, 2, 3, 4, 6, 8]

    /// Common languages listed directly; every other one is under Other….
    package static let languages = [
        "bash", "c", "cpp", "css", "go", "html", "java", "javascript", "json", "lua", "markdown", "python", "ruby",
        "rust", "sh", "sql", "swift", "toml", "typescript", "vim", "yaml",
    ]

    package static func encoding(_ status: FileStatus) -> String {
        let name =
            encodings.first { $0.name == status.encoding.lowercased() }.map { $0.title } ?? status.encoding.uppercased()
        let short = name.split(separator: " (").first.map(String.init) ?? name
        return status.byteOrderMark ? short + " with BOM" : short
    }

    package static func format(_ status: FileStatus) -> String {
        switch status.format {
        case "dos": "CRLF"
        case "mac": "CR"
        default: "LF"
        }
    }

    package static func indent(_ status: FileStatus) -> String {
        status.spaces ? "Spaces: \(status.width)" : "Tab Size: \(status.width)"
    }

    package static func language(_ name: String) -> String {
        let known = [
            "": "Plain Text", "cpp": "C++", "cs": "C#", "css": "CSS", "html": "HTML", "javascript": "JavaScript",
            "json": "JSON", "jsonc": "JSON with Comments", "objc": "Objective-C", "sh": "Shell", "sql": "SQL",
            "toml": "TOML", "typescript": "TypeScript", "typescriptreact": "TypeScript React",
            "javascriptreact": "JavaScript React", "vim": "Vim Script", "yaml": "YAML", "xml": "XML", "php": "PHP",
            "text": "Plain Text",
        ]
        if let title = known[name] { return title }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}
