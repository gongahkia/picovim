package struct MouseInput: Sendable, Equatable {
    package enum Button: String, Sendable { case left, right, middle }
    package enum Direction: String, Sendable { case up, down, left, right }
    package enum Action: Sendable, Equatable {
        case press(Button)
        case release(Button)
        case drag(Button)
        case wheel(Direction)
    }

    package let action: Action
    package let modifiers: String
    package let row: Int
    package let column: Int

    package init(action: Action, modifiers: String, row: Int, column: Int) {
        self.action = action
        self.modifiers = modifiers
        self.row = row
        self.column = column
    }
}

extension NeovimSession {
    package func mouse(_ event: MouseInput) async throws {
        guard (0..<Frame.maxAxis).contains(event.row), (0..<Frame.maxAxis).contains(event.column) else {
            throw NeovimError.malformed("invalid mouse position")
        }
        let pair: (String, String) =
            switch event.action {
            case .press(let button): (button.rawValue, "press")
            case .release(let button): (button.rawValue, "release")
            case .drag(let button): (button.rawValue, "drag")
            case .wheel(let direction): ("wheel", direction.rawValue)
            }
        // Grid zero addresses the entire Neovim-composited UI, including floats.
        try await rpc.call(
            "nvim_input_mouse",
            [.string(pair.0), .string(pair.1), .string(event.modifiers), .int(0), .int(event.row), .int(event.column)])
    }
}
