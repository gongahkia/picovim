import Foundation

/// The acknowledgement is a byte count in the original key notation.
struct InputBytes {
    private var pending: Data
    private var stalled = false
    var isEmpty: Bool { pending.isEmpty }

    init(_ notation: String) {
        pending = Data(notation.utf8)
    }

    var next: Data? {
        guard !pending.isEmpty else { return nil }
        var chunk = pending.prefix(2048)
        if chunk.endIndex < pending.endIndex {
            while chunk.endIndex > chunk.startIndex && pending[chunk.endIndex] & 0xc0 == 0x80 {
                chunk.removeLast()
            }
            if let start = chunk.lastIndex(of: 60), start > chunk.startIndex, !chunk[start...].contains(62) {
                chunk = chunk[..<start]
            }
        }
        return chunk
    }

    mutating func accept(_ count: Int, offered: Int) throws {
        guard count >= 0, count <= offered, offered <= pending.count, !(count == 0 && stalled) else {
            throw NeovimError.transport("nvim_input accepted \(count) of \(offered) bytes")
        }
        stalled = count == 0
        pending.removeFirst(count)
    }
}
