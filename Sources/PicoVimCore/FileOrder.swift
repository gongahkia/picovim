import Foundation

/// Which changed files to read first: code, then what configures and
/// explains it, then its tests, then what a tool wrote.
package enum FileImportance: Int, Comparable, Sendable {
    case code, settings, documents, tests, samples, generated

    package static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Listed in grey: rarely what a change is about.
    package var minor: Bool { self >= .tests }

    package init(path: String) {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        let name = parts.last ?? ""
        let folders = Set(parts.dropLast())
        let dot = name.lastIndex(of: ".")
        let kind = dot.map { String(name[name.index(after: $0)...]) } ?? ""
        let stem = dot.map { String(name[..<$0]) } ?? name
        let locks: Set = [
            "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "bun.lockb", "go.sum", "package.resolved",
            "lazy-lock.json", "gradle.lockfile",
        ]
        let words = Set(stem.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        // As written: "UserTests" ends in a word, "contests" does not.
        let written = path.split(separator: "/").last.map { String($0.prefix(stem.count)) } ?? ""
        if locks.contains(name) || ["lock", "map", "pbxproj"].contains(kind) || words.contains("generated")
            || [".min", ".pb", ".g", "_pb2"].contains(where: stem.hasSuffix)
            || !folders.isDisjoint(with: [
                "node_modules", "vendor", "third_party", "dist", "generated", "__generated__",
            ])
        {
            self = .generated
        } else if !folders.isDisjoint(with: [
            "fixtures", "__fixtures__", "fixture", "testdata", "snapshots", "__snapshots__", "__mocks__", "golden",
        ]) || ["snap", "golden"].contains(kind) {
            self = .samples
        } else if !folders.isDisjoint(with: ["tests", "test", "__tests__", "spec", "specs", "e2e"])
            || !words.isDisjoint(with: ["test", "tests", "spec"])
            || ["Test", "Tests", "Spec"].contains(where: written.hasSuffix)
            || parts.dropLast().contains(where: { $0.hasSuffix("tests") })
        {
            self = .tests
        } else if ["md", "markdown", "rst", "adoc", "txt", "org"].contains(kind) && name != "cmakelists.txt"
            || ["license", "changelog", "authors", "readme"].contains(stem)
        {
            self = .documents
        } else if ["json", "yaml", "yml", "toml", "ini", "cfg", "conf", "plist", "xml", "xcconfig", "csv"].contains(
            kind)
            || name.hasPrefix(".") || folders.contains(".github")
        {
            self = .settings
        } else {
            self = .code
        }
    }

    /// Sorts by importance, then by how much changed, then by name.
    package static func sorted<Item>(
        _ items: [Item], path: (Item) -> String, size: (Item) -> Int
    ) -> [Item] {
        items.map { (item: $0, rank: Self(path: path($0)), size: size($0), path: path($0)) }
            .sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                return $0.size != $1.size ? $0.size > $1.size : $0.path < $1.path
            }
            .map(\.item)
    }
}
