import CMsgpack
import Foundation

// Neovim uses string-keyed dictionaries and signed 64-bit API integers.
enum Value: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case binary(Data)
    case array([Value])
    case map([String: Value])
    case ext(Int8, Data)

    func elements(_ minimum: Int = 0) throws -> [Value] {
        guard case .array(let values) = self, values.count >= minimum else {
            throw NeovimError.malformed("expected an array with at least \(minimum) items")
        }
        return values
    }

    var number: Int {
        get throws {
            guard case .int(let value) = self else { throw NeovimError.malformed("expected integer") }
            return value
        }
    }

    var text: String {
        get throws {
            guard case .string(let value) = self else { throw NeovimError.malformed("expected string") }
            return value
        }
    }

    var flag: Bool {
        get throws {
            guard case .bool(let value) = self else { throw NeovimError.malformed("expected boolean") }
            return value
        }
    }

    func encoded() throws -> Data {
        var buffer = msgpack_sbuffer()
        defer { msgpack_sbuffer_destroy(&buffer) }
        try withUnsafeMutablePointer(to: &buffer) { pointer in
            var packer = msgpack_packer()
            msgpack_packer_init(&packer, pointer, msgpack_sbuffer_write)
            try pack(into: &packer)
        }
        return Data(bytes: buffer.data, count: buffer.size)
    }

    private func pack(into packer: inout msgpack_packer) throws {
        func check(_ result: Int32) throws {
            guard result == 0 else { throw NeovimError.transport("MessagePack encoding failed") }
        }

        switch self {
        case .null: try check(msgpack_pack_nil(&packer))
        case .bool(let value): try check(value ? msgpack_pack_true(&packer) : msgpack_pack_false(&packer))
        case .int(let value): try check(msgpack_pack_int64(&packer, Int64(value)))
        case .double(let value): try check(msgpack_pack_double(&packer, value))
        case .string(var value):
            try value.withUTF8 { try check(msgpack_pack_str_with_body(&packer, $0.baseAddress, $0.count)) }
        case .binary(let bytes):
            try bytes.withUnsafeBytes { try check(msgpack_pack_bin_with_body(&packer, $0.baseAddress, $0.count)) }
        case .ext(let type, let bytes):
            try bytes.withUnsafeBytes { try check(msgpack_pack_ext_with_body(&packer, $0.baseAddress, $0.count, type)) }
        case .array(let values):
            try check(msgpack_pack_array(&packer, values.count))
            for value in values { try value.pack(into: &packer) }
        case .map(let dictionary):
            try check(msgpack_pack_map(&packer, dictionary.count))
            for (key, value) in dictionary {
                try Value.string(key).pack(into: &packer)
                try value.pack(into: &packer)
            }
        }
    }

    // Copy all data before msgpack-c releases the current object's zone.
    fileprivate init(_ object: msgpack_object) throws {
        let value = object.via
        switch object.type {
        case MSGPACK_OBJECT_NIL: self = .null
        case MSGPACK_OBJECT_BOOLEAN: self = .bool(value.boolean)
        case MSGPACK_OBJECT_POSITIVE_INTEGER:
            guard let integer = Int(exactly: value.u64) else {
                throw NeovimError.malformed("integer out of range")
            }
            self = .int(integer)
        case MSGPACK_OBJECT_NEGATIVE_INTEGER: self = .int(Int(value.i64))
        case MSGPACK_OBJECT_FLOAT32, MSGPACK_OBJECT_FLOAT64: self = .double(value.f64)
        case MSGPACK_OBJECT_STR:
            let bytes = UnsafeRawBufferPointer(start: value.str.ptr, count: Int(value.str.size))
            self = .string(String(decoding: bytes, as: UTF8.self))
        case MSGPACK_OBJECT_BIN:
            self = .binary(Data(bytes: value.bin.ptr, count: Int(value.bin.size)))
        case MSGPACK_OBJECT_EXT:
            self = .ext(value.ext.type, Data(bytes: value.ext.ptr, count: Int(value.ext.size)))
        case MSGPACK_OBJECT_ARRAY:
            let items = UnsafeBufferPointer(start: value.array.ptr, count: Int(value.array.size))
            self = .array(try items.map(Value.init))
        case MSGPACK_OBJECT_MAP:
            let items = UnsafeBufferPointer(start: value.map.ptr, count: Int(value.map.size))
            var dictionary: [String: Value] = [:]
            for pair in items {
                let key = try Value(pair.key).text
                dictionary[key] = try Value(pair.val)
            }
            self = .map(dictionary)
        default: throw NeovimError.malformed("unknown MessagePack type")
        }
    }

    func handle(type: Int8) throws -> Int {
        if case .int(let id) = self, id > 0 { return id }
        guard case .ext(type, let data) = self, (1...9).contains(data.count) else {
            throw NeovimError.malformed("unexpected handle type or size")
        }
        var unpacked = msgpack_unpacked()
        defer { msgpack_unpacked_destroy(&unpacked) }
        var offset = 0
        let result = data.withUnsafeBytes {
            msgpack_unpack_next(&unpacked, $0.bindMemory(to: CChar.self).baseAddress, $0.count, &offset)
        }
        guard result == MSGPACK_UNPACK_SUCCESS, offset == data.count,
            case .int(let id) = try Value(unpacked.data), id > 0
        else {
            throw NeovimError.malformed("invalid handle payload")
        }
        return id
    }
}

final class MessageStream {
    private let decoder: UnsafeMutablePointer<msgpack_unpacker>
    private let limit: Int

    init(limit: Int = 16 * 1024 * 1024) throws {
        guard let decoder = msgpack_unpacker_new(32 * 1024) else {
            throw NeovimError.transport("could not allocate MessagePack decoder")
        }
        self.decoder = decoder
        self.limit = limit
    }

    deinit { msgpack_unpacker_free(decoder) }

    func feed(_ bytes: Data, consume: (Value) throws -> Void) throws {
        guard !bytes.isEmpty else { return }
        guard msgpack_unpacker_reserve_buffer(decoder, bytes.count) else {
            throw NeovimError.transport("could not grow MessagePack buffer")
        }
        bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: msgpack_unpacker_buffer(decoder), count: bytes.count))
        msgpack_unpacker_buffer_consumed(decoder, bytes.count)

        var unpacked = msgpack_unpacked()
        defer { msgpack_unpacked_destroy(&unpacked) }
        while true {
            var size = 0
            switch msgpack_unpacker_next_with_size(decoder, &unpacked, &size) {
            case MSGPACK_UNPACK_SUCCESS:
                guard size <= limit else { throw NeovimError.malformed("oversized message") }
                try consume(Value(unpacked.data))
            case MSGPACK_UNPACK_CONTINUE:
                guard msgpack_unpacker_message_size(decoder) <= limit else {
                    throw NeovimError.malformed("oversized partial message")
                }
                return
            default: throw NeovimError.malformed("MessagePack decoding failed")
            }
        }
    }

    func finish() throws {
        guard msgpack_unpacker_message_size(decoder) == 0 else {
            throw NeovimError.malformed("truncated MessagePack message")
        }
    }
}
