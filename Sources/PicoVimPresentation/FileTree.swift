import Foundation
import PicoVimCore

/// The Files sidebar's tree, built from the flat list Go to File already
/// makes (so `.gitignore` applies). Entries are addressed by index; folders
/// come first, then names in Finder order. Pure, so it is tested anywhere.
package struct FileTree: Sendable, Equatable {
    package struct Entry: Sendable, Equatable {
        package let name: String
        /// Relative to the root, with "/" separators; empty for the root.
        package let path: String
        package let isDirectory: Bool
        package let parent: Int?
    }

    package private(set) var entries: [Entry]
    private var childIndices: [[Int]]
    private var byPath: [String: Int]

    package static let root = 0

    package init(paths: [String]) {
        entries = [Entry(name: "", path: "", isDirectory: true, parent: nil)]
        childIndices = [[]]
        byPath = ["": 0]
        for path in paths where !path.isEmpty {
            var parent = Self.root
            var prefix = ""
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            for (offset, part) in parts.enumerated() {
                prefix = prefix.isEmpty ? String(part) : prefix + "/" + part
                if let existing = byPath[prefix] {
                    parent = existing
                    continue
                }
                let directory = offset < parts.count - 1
                entries.append(Entry(name: String(part), path: prefix, isDirectory: directory, parent: parent))
                childIndices.append([])
                let index = entries.count - 1
                byPath[prefix] = index
                childIndices[parent].append(index)
                parent = index
            }
        }
        let snapshot = entries
        for index in childIndices.indices {
            childIndices[index].sort { a, b in
                let left = snapshot[a]
                let right = snapshot[b]
                if left.isDirectory != right.isDirectory { return left.isDirectory }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }
    }

    package var count: Int { entries.count - 1 }

    package func children(of index: Int) -> [Int] {
        childIndices.indices.contains(index) ? childIndices[index] : []
    }

    package func index(of path: String) -> Int? { byPath[path] }

    /// From the top folder down to the entry's parent, for revealing it.
    package func ancestors(of index: Int) -> [Int] {
        var result: [Int] = []
        var next = entries[index].parent
        while let current = next, current != Self.root {
            result.insert(current, at: 0)
            next = entries[current].parent
        }
        return result
    }
}

/// How Git sees a file, as the sidebar marks it.
package enum FileMark: Int, Sendable, Comparable {
    case staged = 1
    case untracked
    case modified
    case added
    case conflict

    package static func < (lhs: FileMark, rhs: FileMark) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The letter Git and most editors use.
    package var letter: String {
        switch self {
        case .staged: "S"
        case .untracked: "U"
        case .modified: "M"
        case .added: "A"
        case .conflict: "!"
        }
    }
}

/// Git marks keyed by path relative to the sidebar's root. A folder carries
/// the strongest mark among the files under it.
package struct FileMarks: Sendable, Equatable {
    package private(set) var files: [String: FileMark] = [:]
    package private(set) var folders: [String: FileMark] = [:]

    package init() {}

    /// `status` paths are relative to `gitRoot`; `root` is the folder the
    /// sidebar shows, which may be inside the repository or the same.
    package init(_ status: GitStatus, gitRoot: String, root: String) {
        let base = gitRoot.hasSuffix("/") ? gitRoot : gitRoot + "/"
        let shown = root.hasSuffix("/") ? root : root + "/"
        for entry in status.entries {
            let absolute = base + entry.path
            guard absolute.hasPrefix(shown) else { continue }
            let relative = String(absolute.dropFirst(shown.count))
            let mark: FileMark =
                entry.conflicted
                ? .conflict
                : entry.untracked
                    ? .untracked
                    : entry.changed ? .modified : entry.index == "A" ? .added : .staged
            files[relative] = mark
            var folder = (relative as NSString).deletingLastPathComponent
            while !folder.isEmpty {
                if (folders[folder] ?? .staged) <= mark { folders[folder] = mark }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
    }

    package func mark(for path: String, isDirectory: Bool) -> FileMark? {
        isDirectory ? folders[path] : files[path]
    }
}
