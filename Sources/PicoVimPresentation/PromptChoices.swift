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
