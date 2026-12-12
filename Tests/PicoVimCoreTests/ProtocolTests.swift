import Testing

@testable import PicoVimCore

struct ProtocolTests {
    private func info(
        methods: Set<String> = Capabilities.requiredMethods,
        events: Set<String> = Capabilities.requiredEvents,
        options: [String] = ["ext_linegrid", "rgb", "ext_tabline", "ext_multigrid"]
    ) -> Value {
        .array([
            .int(9),
            .map([
                "version": .map(["major": .int(0), "minor": .int(12), "patch": .int(1), "api_level": .int(14)]),
                "types": .map(["Buffer": .map(["id": .int(4)])]),
                "functions": .array(methods.map { .map(["name": .string($0)]) }),
                "ui_events": .array(events.map { .map(["name": .string($0)]) }),
                "ui_options": .array(options.map(Value.string)),
            ]),
        ])
    }

    @Test func onlyRequestsImplementedOptions() throws {
        let api = try Capabilities(info())
        #expect(api.version == "0.12.1")
        #expect(api.channel == 9)
        #expect(api.bufferType == 4)
        #expect(api.attachOptions == .map(["rgb": .bool(true), "ext_linegrid": .bool(true)]))
        let limited = try Capabilities(info(options: ["ext_linegrid"]))
        #expect(limited.attachOptions == .map(["ext_linegrid": .bool(true)]))
    }

    @Test func refusesMissingCapabilitiesBeforeAttach() {
        for value in [
            info(options: ["ext_multigrid"]), info(methods: Capabilities.requiredMethods.subtracting(["nvim_input"])),
            info(events: Capabilities.requiredEvents.subtracting(["flush"])), .array([]),
        ] {
            #expect(throws: NeovimError.self) { try Capabilities(value) }
        }
    }

    @Test func validatesRPCEnvelopes() throws {
        let redraw = try RPCMessage(.array([.int(2), .string("redraw"), .array([])]))
        #expect(redraw == .notification(method: "redraw", arguments: []))
        let response = try RPCMessage(.array([.int(1), .int(5), .null, .int(7)]))
        #expect(response == .response(id: 5, error: .null, result: .int(7)))
        for fields: [Value] in [[], [.int(1), .int(5), .null], [.int(2), .int(2), .null], [.int(8), .int(1), .null]] {
            #expect(throws: NeovimError.self) { try RPCMessage(.array(fields)) }
        }
    }
}
