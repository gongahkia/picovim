import Foundation

/// One button of a Neovim confirm prompt such as `[Y]es, (N)o, (C)ancel: `.
package struct PromptChoice: Equatable, Sendable {
    package let title: String
    /// The key that answers with this choice.
    package let key: String
    /// Neovim's default, marked with square brackets.
    package let isDefault: Bool

    package init(title: String, key: String, isDefault: Bool) {
        self.title = title
        self.key = key
        self.isDefault = isDefault
    }

    /// The choices of a `confirm()`-style prompt, or none when the prompt is
    /// something else, such as inputlist()'s "Type number and <Enter>".
    package static func parse(_ prompt: String) -> [PromptChoice] {
        var body = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasSuffix(":") { body.removeLast() }
        let items = body.split(whereSeparator: { $0 == "\n" }).flatMap { $0.components(separatedBy: ", ") }
        var choices: [PromptChoice] = []
        for item in items.map({ $0.trimmingCharacters(in: .whitespaces) }) where !item.isEmpty {
            guard let choice = choice(item) else { return [] }
            choices.append(choice)
        }
        guard choices.count >= 2, choices.filter(\.isDefault).count <= 1,
            Set(choices.map { $0.key.lowercased() }).count == choices.count
        else { return [] }
        return choices
    }

    private static func choice(_ item: String) -> PromptChoice? {
        let characters = Array(item)
        for index in characters.indices.dropLast(2) {
            let open = characters[index]
            let close = characters[index + 2]
            guard (open == "[" && close == "]") || (open == "(" && close == ")") else { continue }
            let key = characters[index + 1]
            guard !key.isWhitespace else { continue }
            var title = characters
            title.removeSubrange(index...index + 2)
            title.insert(key, at: index)
            return PromptChoice(title: String(title), key: String(key), isDefault: open == "[")
        }
        return nil
    }
}

/// A list Neovim asks about by number: `:tselect`, `g]`, `z=`, `inputlist()`
/// and `:browse oldfiles`.
package struct NumberedChoices: Equatable, Sendable {
    package let title: String
    package let items: [String]
    /// What to type for each item.
    package let numbers: [Int]

    /// nil unless `prompt` asks for a number and `message` lists something.
    package init?(message: String, prompt: String) {
        guard prompt.hasPrefix("Type number and <Enter>") else { return nil }
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var title: [String] = []
        var items: [String] = []
        var numbers: [Int] = []
        for line in lines {
            if let (number, text) = Self.numbered(line), number == (numbers.last ?? 0) + 1 {
                items.append(text)
                numbers.append(number)
            } else if items.isEmpty {
                title.append(line)
            } else if case let more = Self.squeezed(line), !more.isEmpty {
                items[items.count - 1] += "  " + more
            }
        }
        // inputlist() with plain strings: the first is the question, and each other counts by its place.
        if items.isEmpty, lines.count > 1 {
            title = [lines[0]]
            items = lines.dropFirst().map(Self.squeezed)
            numbers = Array(1..<lines.count)
        }
        guard !items.isEmpty else { return nil }
        self.title = title.map(Self.squeezed).filter { !$0.isEmpty }.joined(separator: " ")
        self.items = items
        self.numbers = numbers
    }

    private static func numbered(_ line: String) -> (Int, String)? {
        var rest = line.drop { $0 == " " || $0 == ">" }  // > marks the current tag
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard let number = Int(digits) else { return nil }
        rest = rest.dropFirst(digits.count)
        guard let next = rest.first, ":.) ".contains(next) else { return nil }
        return (number, squeezed(String(rest.dropFirst())))
    }

    /// Columns padded for a terminal, two spaces apart.
    private static func squeezed(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }
}

/// Neovim's question about a swap file another session left behind.
package struct SwapQuestion: Equatable, Sendable {
    package let file: String
    package let details: [String]
    /// The session that owns it still runs.
    package let running: Bool

    package init?(message: String) {
        guard message.contains("Found a swap file by the name") else { return nil }
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ key: String) -> String? {
            lines.first { $0.hasPrefix(key) }.map { $0.dropFirst(key.count).trimmingCharacters(in: .whitespaces) }
        }
        let quoted = value("While opening file")?.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        file = quoted ?? value("file name:") ?? ""
        let process = value("process ID:") ?? ""
        running = process.contains("STILL RUNNING")
        var details: [String] = []
        if let owner = lines.first(where: { $0.contains("dated:") }), let at = owner.range(of: "dated:") {
            details.append("Last written \(owner[at.upperBound...].trimmingCharacters(in: .whitespaces)).")
        }
        switch value("modified:") {
        case "YES"?: details.append("It holds changes that were never saved.")
        case "no"?: details.append("It holds no unsaved changes.")
        default: break
        }
        self.details = details
    }

    package var title: String {
        let name = file.split(separator: "/").last.map(String.init) ?? "This file"
        return running ? "“\(name)” is open in another Neovim" : "“\(name)” was left open by a session that ended"
    }

    package var explanation: String {
        let advice =
            running
            ? "Editing it here too can lose changes made there."
            : "Recover brings those changes back into the editor; the file is not written until you save."
        return (details + [advice]).joined(separator: " ")
    }
}
