import Foundation

/// A virtual UTF-16 document containing only the current preedit. We cannot
/// safely replace arbitrary surrounding text in a modal, remotely owned buffer.
package struct Composition {
    package static let unspecified = NSRange(location: NSNotFound, length: 0)
    package private(set) var text = ""
    package private(set) var selection = NSRange(location: 0, length: 0)
    package var marked: NSRange {
        text.isEmpty ? Self.unspecified : NSRange(location: 0, length: text.utf16.count)
    }

    package init() {}

    /// Snap selections and substring requests to whole extended graphemes.
    private static func aligned(_ range: NSRange, in value: String) -> NSRange? {
        let count = value.utf16.count
        guard range.location >= 0, range.location <= count, range.length >= 0 else { return nil }
        let end = range.location + min(range.length, count - range.location)
        var lower = 0
        var upper = 0
        for character in value {
            if upper <= range.location { lower = upper }
            if upper >= end { break }
            upper += character.utf16.count
        }
        if range.location == count { lower = count }
        return NSRange(location: lower, length: range.length == 0 ? 0 : upper - lower)
    }

    package func range(for proposed: NSRange) -> NSRange? {
        Self.aligned(proposed, in: text)
    }

    package func replacing(_ replacement: NSRange, with value: String) -> String? {
        if replacement.location == NSNotFound { return value }
        // Never expand a destructive replacement across a grapheme boundary.
        guard replacement == range(for: replacement), let range = Range(replacement, in: text) else { return nil }
        return text.replacingCharacters(in: range, with: value)
    }

    @discardableResult
    package mutating func mark(_ value: String, selected: NSRange, replacing range: NSRange) -> Bool {
        guard let next = replacing(range, with: value) else { return false }
        let start = range.location == NSNotFound ? 0 : range.location
        let length = value.utf16.count
        let offset = min(max(0, selected.location), length)
        let proposed = NSRange(location: start + offset, length: min(max(0, selected.length), length - offset))
        guard let selected = Self.aligned(proposed, in: next) else { return false }
        text = next
        selection = selected
        return true
    }

    package mutating func cancel() { self = Composition() }
}
