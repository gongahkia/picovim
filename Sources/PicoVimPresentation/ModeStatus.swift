import Foundation
import PicoVimCore

/// Neovim's mode and what it shows beside it, for the native status bar.
package struct ModeStatus: Equatable, Sendable {
    /// "NORMAL", "INSERT", "VISUAL LINE" and so on.
    package let name: String
    /// Pending keys, a recording register or completion progress.
    package let detail: String

    package init(name: String, detail: String = "") {
        self.name = name
        self.detail = detail
    }

    /// nil unless PicoVim shows Neovim's messages: otherwise Neovim draws
    /// the mode itself.
    package init?(_ frame: Frame) {
        guard frame.externalMessages else { return nil }
        self.init(
            mode: frame.mode, shown: frame.external.showMode.text, keys: frame.external.showCommand.text)
    }

    /// `mode` is the cursor mode, always known; `shown` is what 'showmode'
    /// wrote, such as "-- VISUAL LINE --recording @q", or empty.
    package init(mode: String, shown: String, keys: String) {
        var name =
            switch mode {
            case let mode where mode.hasPrefix("cmdline"): "COMMAND"
            case "insert", "showmatch": "INSERT"
            case "replace": "REPLACE"
            case "visual": "VISUAL"
            case "visual_select": "SELECT"
            case "terminal": "TERMINAL"
            default: "NORMAL"
            }
        var rest = shown.trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("-- "), let end = rest.dropFirst(3).range(of: " --") {
            let written = rest.dropFirst(3)[..<end.lowerBound]
            if name != "COMMAND" { name = String(written) }
            rest = String(rest[end.upperBound...])
        } else if rest.hasPrefix("-- ") {
            // "-- Keyword completion (^N^P) match 1 of 3"
            rest.removeFirst(3)
        }
        self.init(
            name: name,
            detail: [rest, keys].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: "   "))
    }

    /// What the status line plugins' own mode sections write.
    private static let pluginNames: Set<String> = [
        "NORMAL", "O-PENDING", "OP PENDING", "VISUAL", "V-LINE", "V-BLOCK", "SELECT", "S-LINE", "S-BLOCK", "INSERT",
        "REPLACE", "V-REPLACE", "V REPLACE", "COMMAND", "EX", "MORE", "CONFIRM", "SHELL", "TERMINAL", "PROMPT",
    ]
    /// And in a narrow window, where airline and mini.statusline shorten them.
    private static let shortNames: Set<String> = [
        "N", "I", "V", "V-L", "V-B", "S", "S-L", "S-B", "R", "C", "P", "T", "SH",
    ]

    /// Whether a status line with these pieces already says the mode, as
    /// "NORMAL", "Normal", "INSERT | PASTE" or, leading the line, "N".
    package static func isShown(in labels: [String]) -> Bool {
        labels.enumerated().contains { index, label in
            let name = label.components(separatedBy: " | ")[0]
            guard name == name.uppercased() || name == name.capitalized else { return false }
            return pluginNames.contains(name.uppercased()) || index == 0 && shortNames.contains(name.uppercased())
        }
    }
}
