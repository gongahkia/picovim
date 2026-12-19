import Foundation

/// A `picovim://` link, in TextMate's `txmt://` form:
/// `picovim://open?url=file:///path/to/file&line=12&column=5`. Line and
/// column are 1-based and optional. Only absolute file paths are accepted.
package struct OpenURL: Equatable, Sendable {
    package let path: String
    package let line: Int?
    package let column: Int?

    package init?(_ url: URL) {
        guard url.scheme?.lowercased() == "picovim", url.host?.lowercased() == "open",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let target = items.first(where: { $0.name == "url" })?.value
        else { return nil }
        let path: String
        if let file = URL(string: target), file.isFileURL {
            path = file.path
        } else if target.hasPrefix("/") {
            path = target
        } else {
            return nil
        }
        guard !path.isEmpty, !path.contains("\0") else { return nil }
        self.path = (path as NSString).standardizingPath
        func number(_ name: String) -> Int? {
            items.first(where: { $0.name == name })?.value.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        }
        line = number("line")
        column = number("column")
    }
}
