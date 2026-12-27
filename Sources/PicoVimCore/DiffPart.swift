import Foundation

/// Some changed lines of one file's diff, by their line numbers.
package struct DiffPart: Sendable, Equatable {
    package enum Action: Sendable { case stage, unstage, discard }

    /// Removed lines by old number, added lines by new number.
    package var removed: Set<Int> = []
    package var added: Set<Int> = []

    package init(_ lines: some Sequence<FileDiff.Line>) {
        for line in lines {
            switch line.kind {
            case .removed: removed.insert(line.old)
            case .added: added.insert(line.new)
            case .context: break
            }
        }
    }

    package var isEmpty: Bool { removed.isEmpty && added.isEmpty }
}

/// One file's diff as git's exact bytes, to build a file with only some of
/// its changes.
struct RawDiff {
    struct Line {
        let kind: FileDiff.Kind
        /// The place in each file, counted even where the line has none.
        let old: Int
        let new: Int
        /// With its line ending, if it has one.
        var bytes: Data
    }

    var lines: [Line] = []

    static func split(_ data: Data) -> [Data] {
        var result: [Data] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A).map { $0 + 1 } ?? data.endIndex
            result.append(Data(data[start..<end]))
            start = end
        }
        return result
    }

    /// A file with no old version.
    init(contents: Data) {
        lines = Self.split(contents).enumerated().map { Line(kind: .added, old: 1, new: $0 + 1, bytes: $1) }
    }

    /// The first file of git's output.
    init(_ output: Data) {
        var (old, oldLeft, new, newLeft) = (0, 0, 0, 0)
        var files = 0
        for text in Self.split(output) {
            if oldLeft > 0 || newLeft > 0 || text.first == UInt8(ascii: "\\") {
                let bytes = Data(text.dropFirst())
                switch text.first {
                case UInt8(ascii: "\\"):  // "\ No newline at end of file"
                    guard let last = lines.indices.last, lines[last].bytes.last == 0x0A else { continue }
                    lines[last].bytes.removeLast()
                case UInt8(ascii: "-"):
                    lines.append(Line(kind: .removed, old: old, new: new, bytes: bytes))
                    (old, oldLeft) = (old + 1, oldLeft - 1)
                case UInt8(ascii: "+"):
                    lines.append(Line(kind: .added, old: old, new: new, bytes: bytes))
                    (new, newLeft) = (new + 1, newLeft - 1)
                default:
                    lines.append(Line(kind: .context, old: old, new: new, bytes: bytes))
                    (old, oldLeft, new, newLeft) = (old + 1, oldLeft - 1, new + 1, newLeft - 1)
                }
                continue
            }
            if text.starts(with: Data("diff --".utf8)) {
                files += 1
                if files > 1 { return }
            }
            guard text.starts(with: Data("@@ ".utf8)),
                let header = FileDiff.hunkHeader(String(decoding: text, as: UTF8.self))
            else { continue }
            // An empty side is named by the line before it.
            old = header.old + (header.oldCount == 0 ? 1 : 0)
            new = header.new + (header.newCount == 0 ? 1 : 0)
            (oldLeft, newLeft) = (header.oldCount, header.newCount)
        }
    }

    /// Whether the part is every change there is.
    func isWhole(_ part: DiffPart) -> Bool { lines.allSatisfy { $0.kind == .context || has($0, part) } }

    private func has(_ line: Line, _ part: DiffPart) -> Bool {
        switch line.kind {
        case .removed: part.removed.contains(line.old)
        case .added: part.added.contains(line.new)
        case .context: false
        }
    }

    /// The old file with the part's changes made, or with `undo` the new file
    /// with them taken back. Nil when `base` is not the file git compared;
    /// only its line endings may differ, and those are kept.
    func applying(_ part: DiffPart, to base: Data, undo: Bool) -> Data? {
        let base = Self.split(base)
        func bare(_ line: Data) -> Data {
            var line = line
            if line.last == 0x0A { line.removeLast() }
            if line.last == 0x0D { line.removeLast() }
            return line
        }
        var returns = false
        for line in lines where line.kind != (undo ? .removed : .added) {
            let place = (undo ? line.new : line.old) - 1
            guard base.indices.contains(place), bare(base[place]) == bare(line.bytes) else { return nil }
            if base[place].suffix(2) == Data([0x0D, 0x0A]), line.bytes.suffix(2) != Data([0x0D, 0x0A]) {
                returns = true
            }
        }
        var out: [Data] = []
        var copied = 0
        func emit(_ line: Line) {
            let kept = line.kind == (undo ? .added : .removed)  // it stands in the base
            guard has(line, part) != kept else { return }
            if kept { return out.append(base[(undo ? line.new : line.old) - 1]) }
            var bytes = line.bytes
            if returns, bytes.last == 0x0A { bytes = bare(bytes) + Data([0x0D, 0x0A]) }
            out.append(bytes)
        }
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else {
                index += 1
                continue
            }
            var end = index
            while end < lines.count, lines[end].kind != .context,
                end == index || lines[end].old - lines[end - 1].old <= 1 && lines[end].new - lines[end - 1].new <= 1
            { end += 1 }
            let start = (undo ? lines[index].new : lines[index].old) - 1
            guard start >= copied, start <= base.count else { return nil }
            out += base[copied..<start]
            let removed = lines[index..<end].filter { $0.kind == .removed }
            let added = lines[index..<end].filter { $0.kind == .added }
            if removed.count == added.count {
                // Line for line, so changing one of several keeps its place.
                for (old, new) in zip(removed, added) {
                    emit(old)
                    emit(new)
                }
            } else {
                removed.forEach(emit)
                added.forEach(emit)
            }
            copied = start + (undo ? added.count : removed.count)
            index = end
        }
        out += base[copied...]
        var result = Data()
        for (place, line) in out.enumerated() {
            result += line
            if place < out.count - 1, line.last != 0x0A { result += returns ? [0x0D, 0x0A] : [0x0A] }
        }
        return result
    }
}

extension Git {
    /// Stages, unstages or discards some lines of a file. `shown` is the diff
    /// they were chosen in: if git's has changed since, nothing is done.
    /// Discarding hands a copy of the file to `trash` first. Returns an
    /// error, or nil.
    package static func apply(
        _ action: DiffPart.Action, _ part: DiffPart, of entry: GitStatus.Entry, shown: FileDiff, in root: URL,
        trash: @Sendable (URL) throws -> Void
    ) async -> String? {
        guard !entry.conflicted else { return "Resolve the conflict first" }
        guard !part.isEmpty else { return "No changed lines are selected" }
        let changed = "\(entry.path) changed meanwhile, so nothing was done"
        let url = root.appendingPathComponent(entry.path)
        guard let now = await diff(entry, staged: action == .unstage, in: root), now.path == entry.path,
            now == shown.plain
        else { return changed }
        let raw: RawDiff
        if entry.untracked {
            guard let data = try? Data(contentsOf: url) else { return changed }
            raw = RawDiff(contents: data)
        } else {
            let output = await rawDiff(entry, staged: action == .unstage, in: root)
            guard output.succeeded else { return output.error }
            raw = RawDiff(output.output)
        }
        if raw.isWhole(part) {
            switch action {
            case .stage: return await stage([entry.path], in: root)
            case .unstage: return await unstage([entry.path], in: root)
            case .discard: return await discard(entry, in: root, trash: trash)
            }
        }
        if action == .discard { return discard(part, raw, url: url, changed: changed, trash: trash) }
        return await index(part, raw, of: entry, undo: action == .unstage, changed: changed, in: root)
    }

    private static func discard(
        _ part: DiffPart, _ raw: RawDiff, url: URL, changed: String, trash: (URL) throws -> Void
    ) -> String? {
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        guard type == .typeRegular else { return "Only the whole of this change can be discarded" }
        do {
            let data = try Data(contentsOf: url)
            guard let result = raw.applying(part, to: data, undo: true) else { return changed }
            try keep(url, trash: trash)
            // In place, so its permissions and links stay.
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: 0)
            try file.write(contentsOf: result)
            return nil
        } catch { return "Not discarded: \(error.localizedDescription)" }
    }

    /// Writes the index's version of a file with only a part of its changes.
    private static func index(
        _ part: DiffPart, _ raw: RawDiff, of entry: GitStatus.Entry, undo: Bool, changed: String, in root: URL
    ) async -> String? {
        var raw = raw
        if entry.untracked {
            // Git's own version of it, after any filters.
            let added = await run(["--literal-pathspecs", "add", "-N", "--", entry.path], in: root)
            guard added.succeeded else { return added.error }
            raw = RawDiff(await rawDiff(entry, staged: false, in: root).output)
        }
        let error = await write(part, raw, of: entry, undo: undo, changed: changed, in: root)
        if error != nil, entry.untracked { _ = await unstage([entry.path], in: root) }
        return error
    }

    private static func write(
        _ part: DiffPart, _ raw: RawDiff, of entry: GitStatus.Entry, undo: Bool, changed: String, in root: URL
    ) async -> String? {
        var place = await run(["--literal-pathspecs", "ls-files", "-s", "-z", "--", entry.path], in: root)
        var base = Data()
        if place.output.isEmpty {  // its deletion is staged
            place = await run(["--literal-pathspecs", "ls-tree", "-z", "HEAD", "--", entry.path], in: root)
        } else if let data = await contents(":" + entry.path, in: root) {
            base = data
        } else {
            return changed
        }
        let mode = String(decoding: place.output.prefix(6), as: UTF8.self)
        guard mode.hasPrefix("100") else { return "Only the whole of this change can be staged" }
        guard let result = raw.applying(part, to: base, undo: undo) else { return changed }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-stage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        do { try result.write(to: copy, options: .withoutOverwriting) } catch { return error.localizedDescription }
        let blob = await run(["hash-object", "-w", "--no-filters", "--", copy.path], in: root)
        guard blob.succeeded else { return blob.error }
        let hash = String(decoding: blob.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let update = await run(["update-index", "--add", "--cacheinfo", "\(mode),\(hash),\(entry.path)"], in: root)
        return update.succeeded ? nil : update.error
    }

    /// Hands a copy of a file to `trash`.
    static func keep(_ url: URL, trash: (URL) throws -> Void) throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("picovim-discard-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        try files.copyItem(at: url, to: copy)
        try trash(copy)
    }
}
