/// Fuzzy matching for the command palette. Every query character must appear
/// in order. Word starts, runs and an early first match score higher, so
/// "lsy" ranks "Lazy: Sync" above "Telescope symbols".
package enum PaletteSearch {
    package static func score(_ query: String, in text: String) -> Int? {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !needle.isEmpty else { return 0 }
        let haystack = Array(text)
        let lower = Array(text.lowercased())
        guard lower.count == haystack.count else { return containsScore(needle, in: text.lowercased()) }
        var score = 0
        var position = 0
        var previous = -2
        var first: Int?
        for character in needle {
            var found: Int?
            // Prefer the next word start that matches, then any match.
            var index = position
            while index < lower.count {
                if lower[index] == character {
                    if found == nil { found = index }
                    if isWordStart(haystack, index) {
                        found = index
                        break
                    }
                    // A run continues: stop at the adjacent character.
                    if index == previous + 1 { break }
                }
                index += 1
            }
            guard let match = found else { return nil }
            if first == nil { first = match }
            score += 10
            if isWordStart(haystack, match) { score += 15 }
            if match == previous + 1 { score += 12 }
            score -= min(match - position, 10)
            previous = match
            position = match + 1
        }
        score -= min(first ?? 0, 20)
        // Shorter titles win ties.
        score -= min(haystack.count / 8, 10)
        if text.lowercased().hasPrefix(String(needle)) { score += 25 }
        return score
    }

    /// Ranks by score, keeping the original order for equal scores. An
    /// empty query keeps every item in order.
    package static func rank<Item>(_ items: [Item], query: String, text: (Item) -> String) -> [Item] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return items }
        return items.enumerated()
            .compactMap { offset, item in score(trimmed, in: text(item)).map { (item, $0, offset) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
    }

    private static func isWordStart(_ characters: [Character], _ index: Int) -> Bool {
        guard index > 0 else { return true }
        let before = characters[index - 1]
        let current = characters[index]
        if !(before.isLetter || before.isNumber) { return current.isLetter || current.isNumber }
        return current.isUppercase && before.isLowercase
    }

    // Lowercasing changed the length (rare scripts): plain subsequence check.
    private static func containsScore(_ needle: [Character], in text: String) -> Int? {
        var iterator = text.makeIterator()
        for character in needle {
            while true {
                guard let next = iterator.next() else { return nil }
                if next == character { break }
            }
        }
        return 1
    }
}
