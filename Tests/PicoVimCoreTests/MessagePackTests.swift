import Foundation
import Testing

@testable import PicoVimCore

struct MessagePackTests {
    @Test func fragmentedAndCoalescedMessages() throws {
        let input: [Value] = [
            .array([.int(0), .int(27), .string("nvim_input"), .array([.string("i界<Esc>")])]),
            .map(["bounds": .array([.int(.min), .int(.max)]), "data": .binary(Data([0, 255]))]),
            .ext(1, Data([0xcd, 3, 0xe8])), .string(""), .string("A\0B"),
            .bool(true), .bool(false), .double(0.75), .null,
        ]
        let bytes = try input.reduce(into: Data()) { try $0.append($1.encoded()) }
        for chunkSize in [1, 7, bytes.count] {
            let stream = try MessageStream()
            var output: [Value] = []
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                try stream.feed(bytes[start..<min(start + chunkSize, bytes.count)]) { output.append($0) }
            }
            try stream.finish()
            #expect(input == output)
        }
    }

    @Test func validatesNativeHandleTypeAndPayload() throws {
        let window = Value.ext(1, Data([0xcd, 3, 0xe8]))
        #expect(try window.handle(type: 1) == 1000)
        #expect(throws: NeovimError.self) { try window.handle(type: 0) }
        for invalid in [Value.ext(1, Data([1, 2])), .ext(1, Data([0xcc])), .int(-1), .int(0)] {
            #expect(throws: NeovimError.self) { try invalid.handle(type: 1) }
        }
    }

    @Test func rejectsMalformedTruncatedAndOversizedObjects() throws {
        let stream = try MessageStream()
        try stream.feed(Data([0x92, 0x00])) { _ in Issue.record("published an incomplete array") }
        #expect(throws: NeovimError.self) { try stream.finish() }
        for bytes in [Data([0xc1]), Data([0x81, 1, 0]), Data([0xcf] + Array(repeating: 0xff, count: 8))] {
            #expect(throws: NeovimError.self) { try MessageStream().feed(bytes) { _ in } }
        }
        for bytes in [Data([0xa4, 1, 2, 3, 4]), Data([0xa5, 1, 2, 3, 4])] {
            #expect(throws: NeovimError.self) { try MessageStream(limit: 4).feed(bytes) { _ in } }
        }
    }
}
