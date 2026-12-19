/// Dropped files' paths as text to paste, as a terminal inserts them: space
/// separated, each single-quoted for a shell unless it needs no quoting.
package func insertedPaths(_ paths: [String]) -> String {
    let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/~+-@%,:=")
    return paths.map { path in
        guard !path.isEmpty, path.allSatisfy(plain.contains) else {
            return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }
        return path
    }.joined(separator: " ")
}
