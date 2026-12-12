import Foundation
import IsolatedNeovim
import PicoVimCore

private func createDocument(in root: URL) throws {
    let path = root.appendingPathComponent("rows.txt")
    try Data().write(to: path)
    let output = try FileHandle(forWritingTo: path)
    defer { try? output.close() }
    var batch = Data()
    for row in 1...100_000 {
        let label = "row \(row) "
        batch.append(contentsOf: label.utf8)
        batch.append(contentsOf: repeatElement(UInt8(ascii: "x"), count: 99 - label.utf8.count))
        batch.append(UInt8(ascii: "\n"))
        if row.isMultiple(of: 1000) {
            try output.write(contentsOf: batch)
            batch.removeAll(keepingCapacity: true)
        }
    }
}

func measureScrolling(in profile: Profile, editor: NeovimSession) async throws {
    try createDocument(in: profile.root)
    _ = try await nextMatch(in: editor.frames, "first flush")
    let start = ContinuousClock.now
    try await editor.input(":edit rows.txt<CR>")
    _ = try await nextMatch(in: editor.frames, "file open") {
        $0.rows[0].map(\.text).joined().hasPrefix("row 1 ")
    }
    let openMS = milliseconds(start, .now)
    var completed = 0
    for count in [2000, 18_000] {
        // Keep one reader and one deadline per interval. Creating a task group
        // per frame makes the sampler itself a significant source of allocations.
        var times = try await withTimeout(.seconds(120), "scroll sample") { [completed] in
            var frames = editor.frames.makeAsyncIterator()
            var samples: [Double] = []
            samples.reserveCapacity(count)
            for offset in 0..<count {
                let expected = "row \(completed + offset + 2) "
                let sent = ContinuousClock.now
                try await editor.input("<C-e>")
                while true {
                    guard let frame = try await frames.next() else { throw NeovimError.closed }
                    if frame.rows[0].map(\.text).joined().hasPrefix(expected) { break }
                }
                samples.append(milliseconds(sent, .now))
            }
            return samples
        }
        completed += count
        times.sort()
        let result = [
            "openMS": openMS, "completed": Double(completed),
            "medianMS": (times[count / 2 - 1] + times[count / 2]) / 2,
            "p95MS": times[count * 95 / 100 - 1],
        ]
        FileHandle.standardOutput.write(try JSONEncoder().encode(result) + Data([10]))
        _ = readLine()
    }
}
