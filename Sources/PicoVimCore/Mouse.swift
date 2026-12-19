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
    /// The grid `row` and `column` are in: 0 for the whole composed screen.
    package let grid: Int

    package init(action: Action, modifiers: String, row: Int, column: Int, grid: Int = 0) {
        self.action = action
        self.modifiers = modifiers
        self.row = row
        self.column = column
        self.grid = grid
    }

    /// The same input addressed to the grid under it, under `ext_multigrid`.
    /// Drags and releases stay in the grid the press went to, as Neovim expects.
    package func routed(in frame: Frame, pressed: inout Int?) -> MouseInput {
        guard !frame.layers.isEmpty else { return self }
        let target: (grid: Int, row: Int, column: Int)
        switch action {
        case .drag, .release:
            if let grid = pressed, let layer = frame.layers.first(where: { $0.grid == grid }) {
                target = (grid, row - layer.row, column - layer.column)
            } else if pressed == 1 {
                target = (1, row, column)
            } else {
                target = frame.target(row: row, column: column)
            }
            if case .release = action { pressed = nil }
        case .press, .wheel:
            target = frame.target(row: row, column: column)
            if case .press = action { pressed = target.grid }
        }
        return MouseInput(
            action: action, modifiers: modifiers, row: target.row, column: target.column, grid: target.grid)
    }
}

extension NeovimSession {
    package func mouse(_ event: MouseInput) async throws {
        guard (-Frame.maxAxis..<Frame.maxAxis).contains(event.row),
            (-Frame.maxAxis..<Frame.maxAxis).contains(event.column), event.grid >= 0
        else {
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
        // Under ext_multigrid, the event names the window's grid instead.
        try await rpc.call(
            "nvim_input_mouse",
            [
                .string(pair.0), .string(pair.1), .string(event.modifiers), .int(event.grid), .int(event.row),
                .int(event.column),
            ])
    }
}
