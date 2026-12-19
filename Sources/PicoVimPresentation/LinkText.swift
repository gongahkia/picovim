import Foundation

/// The URL or path-like word under a ⌘-click, from the cells as drawn (each
/// cell's text; an empty string continues a wide character), or nil for a
/// plain word, which keeps the click Neovim's.
package func linkText(in cells: [String], at column: Int) -> String? {
    guard cells.indices.contains(column) else { return nil }
    var column = column
    if cells[column].isEmpty, column > 0 { column -= 1 }
    func stops(_ text: String) -> Bool {
        text.isEmpty
            ? false
            : text.unicodeScalars.contains { scalar in
                scalar.properties.isWhitespace || "\"'`<>│┃|".unicodeScalars.contains(scalar)
            }
    }
    guard !stops(cells[column]) else { return nil }
    var start = column
    while start > 0, !stops(cells[start - 1]) { start -= 1 }
    var end = column + 1
    while end < cells.count, !stops(cells[end]) { end += 1 }
    var word = cells[start..<end].joined()
    // Punctuation around a word in prose, and grep's "file:12:" colon.
    let opening: Set<Character> = ["(", "[", "{"]
    let closing: [Character: Character] = [")": "(", "]": "[", "}": "{"]
    while let first = word.first, opening.contains(first),
        word.filter({ $0 == first }).count > word.filter({ closing[$0] == first }).count
    {
        word.removeFirst()
    }
    while let last = word.last {
        if let open = closing[last], word.filter({ $0 == open }).count < word.filter({ $0 == last }).count {
            word.removeLast()
        } else if ".,;:!?".contains(last) {
            word.removeLast()
        } else {
            break
        }
    }
    let url = word.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://\S+$"#, options: .regularExpression) != nil
    let path = word.contains("/") || word.range(of: #"\.[A-Za-z0-9]+(:\d+){0,2}$"#, options: .regularExpression) != nil
    return url || path || word.hasPrefix("mailto:") ? word : nil
}
