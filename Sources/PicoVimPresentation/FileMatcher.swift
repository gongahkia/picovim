/// Fuzzy file matching for Go to File, over bytes so a hundred thousand
/// paths filter within a keystroke. Every query character must appear in
/// order; matches in the file name, at word starts and in runs score higher.
package struct FileMatcher: Sendable {
    package struct Candidate: Sendable {
        package let path: String
        let lower: [UInt8]
        /// Where the file name starts in `lower`.
        let nameStart: Int
        /// Where the name's extension starts, or the end.
        let stemEnd: Int
        /// Recently used files rank first among equal matches.
        let recency: Int

        init(_ path: String, recency: Int) {
            self.path = path
            var bytes = Array(path.utf8)
            var slash = 0
            var dot = bytes.count
            for index in bytes.indices {
                let byte = bytes[index]
                if byte >= 65 && byte <= 90 { bytes[index] = byte + 32 }
                if byte == 47 {
                    slash = index + 1
                    dot = bytes.count
                } else if byte == 46 && index > slash && dot == bytes.count {
                    dot = index
                }
            }
            lower = bytes
            nameStart = slash
            stemEnd = dot
            self.recency = recency
        }
    }

    package private(set) var candidates: [Candidate]

    package init(paths: [String], recent: [String] = []) {
        var rank: [String: Int] = [:]
        for (index, path) in recent.enumerated() where rank[path] == nil { rank[path] = recent.count - index }
        candidates = paths.map { Candidate($0, recency: rank[$0] ?? 0) }
        // Recent files missing from the index (new, or ignored) still show.
        if !rank.isEmpty {
            let known = Set(paths)
            for path in recent where !known.contains(path) {
                candidates.append(Candidate(path, recency: rank[path] ?? 0))
            }
        }
    }

    /// The best `limit` paths for `query`, best first. An empty query lists
    /// recent files, then the rest in index order.
    package func best(_ query: String, limit: Int = 200) -> [String] {
        bestIndices(query, limit: limit).map { candidates[$0].path }
    }

    /// Indices into `candidates`, best first, for lists whose entries may repeat.
    package func bestIndices(_ query: String, limit: Int = 200) -> [Int] {
        let needle = Array(query.utf8).filter { $0 != 32 }.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }
        if needle.isEmpty {
            let order = candidates.indices.filter { candidates[$0].recency > 0 }
                .sorted { candidates[$0].recency > candidates[$1].recency }
            let others = candidates.indices.lazy.filter { candidates[$0].recency == 0 }
                .prefix(max(0, limit - order.count))
            return Array(order.prefix(limit)) + others
        }
        var scored: [(score: Int, index: Int)] = []
        scored.reserveCapacity(1024)
        let slash = needle.contains(47)
        needle.withUnsafeBufferPointer { query in
            for index in candidates.indices {
                if let score = Self.score(query, candidates[index], slash: slash) { scored.append((score, index)) }
            }
        }
        // A short query can match every path. Scores are small integers, so
        // find the cutoff for the best `limit` with a count, then sort only those.
        if scored.count > limit * 2 {
            var counts: [Int: Int] = [:]
            for item in scored { counts[item.score, default: 0] += 1 }
            var kept = 0
            var cutoff = Int.min
            for score in counts.keys.sorted(by: >) {
                kept += counts[score] ?? 0
                cutoff = score
                if kept >= limit { break }
            }
            scored.removeAll { $0.score < cutoff }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return scored.prefix(limit).map(\.index)
    }

    static func score(_ needle: UnsafeBufferPointer<UInt8>, _ candidate: Candidate, slash: Bool) -> Int? {
        candidate.lower.withUnsafeBufferPointer { text in
            // Cheap rejection first: most paths miss a character.
            guard contains(needle, text, from: 0) else { return nil }
            let lengthPenalty = min(text.count / 10, 10) + candidate.recency * -2
            // Without a slash, the file name is where intent lies.
            if !slash, contains(needle, text, from: candidate.nameStart) {
                let name =
                    match(needle, text, from: candidate.nameStart, boundaries: true)
                    ?? match(needle, text, from: candidate.nameStart, boundaries: false) ?? 0
                var bonus = 100
                let stemLength = candidate.stemEnd - candidate.nameStart
                if stemLength == needle.count { bonus += 40 }  // "find" for Find.swift
                bonus -= min(max(stemLength - needle.count, 0), 20)
                return name + bonus - lengthPenalty
            }
            let whole =
                match(needle, text, from: 0, boundaries: true) ?? match(needle, text, from: 0, boundaries: false)
            return whole.map { $0 - lengthPenalty }
        }
    }

    @inline(__always)
    static func contains(_ needle: UnsafeBufferPointer<UInt8>, _ text: UnsafeBufferPointer<UInt8>, from start: Int)
        -> Bool
    {
        var position = start
        for character in needle {
            while position < text.count && text[position] != character { position += 1 }
            guard position < text.count else { return false }
            position += 1
        }
        return true
    }

    /// Left-to-right matching. With `boundaries`, a later word start or run
    /// wins over the first occurrence; that can fail where plain matching
    /// succeeds, so callers fall back to it.
    static func match(
        _ needle: UnsafeBufferPointer<UInt8>, _ text: UnsafeBufferPointer<UInt8>, from start: Int, boundaries: Bool
    ) -> Int? {
        var score = 0
        var position = start
        var previous = -2
        for character in needle {
            var found = -1
            var index = position
            while index < text.count {
                if text[index] == character {
                    if found < 0 {
                        found = index
                        if !boundaries { break }
                    }
                    if index == previous + 1 || isBoundary(text, index) {
                        found = index
                        break
                    }
                }
                index += 1
            }
            guard found >= 0 else { return nil }
            score += 10
            if isBoundary(text, found) { score += 12 }
            if found == previous + 1 { score += 15 }
            score -= min(found - position, 8)
            previous = found
            position = found + 1
        }
        if start + needle.count <= text.count {
            var prefix = true
            for offset in 0..<needle.count where text[start + offset] != needle[offset] {
                prefix = false
                break
            }
            if prefix { score += 30 }
        }
        return score
    }

    @inline(__always)
    static func isBoundary(_ text: UnsafeBufferPointer<UInt8>, _ index: Int) -> Bool {
        guard index > 0 else { return true }
        switch text[index - 1] {
        case 47, 95, 45, 46, 32: return true  // / _ - . space
        default: return false
        }
    }
}
