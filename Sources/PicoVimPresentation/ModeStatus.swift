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

    /// What lualine's own mode component writes.
    package static let lualineNames: Set<String> = [
        "NORMAL", "O-PENDING", "VISUAL", "V-LINE", "V-BLOCK", "SELECT", "S-LINE", "S-BLOCK", "INSERT", "REPLACE",
        "V-REPLACE", "COMMAND", "EX", "MORE", "CONFIRM", "SHELL", "TERMINAL",
    ]
}
