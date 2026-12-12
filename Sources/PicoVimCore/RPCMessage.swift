enum RPCMessage: Equatable {
    case request(id: Int, method: String, arguments: [Value])
    case response(id: Int, error: Value, result: Value)
    case notification(method: String, arguments: [Value])

    init(_ value: Value) throws {
        let fields = try value.elements(3)
        switch (try fields[0].number, fields.count) {
        case (0, 4):
            self = .request(id: try fields[1].number, method: try fields[2].text, arguments: try fields[3].elements())
        case (1, 4):
            self = .response(id: try fields[1].number, error: fields[2], result: fields[3])
        case (2, 3):
            self = .notification(method: try fields[1].text, arguments: try fields[2].elements())
        default:
            throw NeovimError.malformed("invalid RPC envelope")
        }
    }
}
