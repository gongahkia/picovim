import Foundation

/// The current buffer's undo history from Neovim's own `undotree()`, every
/// state on every branch, newest first. Jumping to one runs `:undo N`, so
/// it is Neovim's undo, and `u` and `<C-r>` carry on from there.
package struct UndoHistory: Sendable, Equatable {
    package struct State: Sendable, Equatable {
        /// The change number; 0 is the buffer before any change.
        package let sequence: Int
        package let time: Date?
        /// The write number, when the buffer was written in this state.
        package let save: Int?
        /// Whether this state is on the path to the current one; states on
        /// branches left by undoing and then changing are not.
        package let onPath: Bool

        package init(sequence: Int, time: Date?, save: Int? = nil, onPath: Bool = true) {
            self.sequence = sequence
            self.time = time
            self.save = save
            self.onPath = onPath
        }
    }

    package let buffer: Int
    package let name: String
    package let current: Int
    /// Newest first, the original state last.
    package let states: [State]

    package init(buffer: Int, name: String, current: Int, states: [State]) {
        self.buffer = buffer
        self.name = name
        self.current = current
        self.states = states
    }

    init?(_ value: Value) {
        guard case .map(let info) = value, case .int(let buffer)? = info["buffer"],
            case .int(let current)? = info["current"], case .array(let list)? = info["states"]
        else { return nil }
        var states: [State] = []
        for entry in list {
            guard case .array(let fields) = entry, fields.count == 4, case .int(let sequence) = fields[0] else {
                continue
            }
            var time: Date?
            if case .int(let seconds) = fields[1], seconds > 0 {
                time = Date(timeIntervalSince1970: TimeInterval(seconds))
            }
            var save: Int?
            if case .int(let number) = fields[2], number > 0 { save = number }
            states.append(State(sequence: sequence, time: time, save: save, onPath: fields[3] == .bool(true)))
        }
        self.init(buffer: buffer, name: (try? info["name"]?.text) ?? "", current: current, states: states)
    }
}

extension NeovimSession {
    /// The current buffer's undo history; nil for a buffer with undo off.
    package func undoHistory() async throws -> UndoHistory? {
        UndoHistory(try await rpc.call("nvim_exec_lua", [.string(Self.undoHistoryScript), .array([])]))
    }

    /// Moves `buffer` to change `sequence` with `:undo`, in the window
    /// showing it. Throws when the buffer is no longer current.
    package func undo(to sequence: Int, in buffer: Int) async throws {
        let reply = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    local buffer, sequence = ...
                    if vim.api.nvim_get_current_buf() ~= buffer then return 'The file is no longer current' end
                    vim.cmd('silent undo ' .. sequence)
                    return ''
                    """),
                .array([.int(buffer), .int(sequence)]),
            ])
        if case .string(let message) = reply, !message.isEmpty { throw NeovimError.incompatible(message) }
    }

    private static let undoHistoryScript = #"""
        local api, fn = vim.api, vim.fn
        local buffer = api.nvim_get_current_buf()
        if vim.bo[buffer].undolevels == 0 or vim.bo[buffer].buftype ~= '' then return nil end
        local tree = fn.undotree(buffer)
        local states, parent = {}, {}
        -- Every entry, with its parent: the entry before it in its list, or
        -- the entry its branch hangs off (an alt list's owner's parent).
        local function walk(entries, above)
          local previous = above
          for _, entry in ipairs(entries) do
            states[#states + 1] = entry
            parent[entry.seq] = previous
            if entry.alt then walk(entry.alt, previous) end
            previous = entry.seq
          end
        end
        walk(tree.entries, 0)
        local path = { [0] = true }
        local at = tree.seq_cur
        while at and at > 0 do
          path[at] = true
          at = parent[at]
        end
        table.sort(states, function(a, b) return a.seq > b.seq end)
        local result = {}
        for _, entry in ipairs(states) do
          result[#result + 1] = { entry.seq, entry.time or 0, entry.save or 0, path[entry.seq] == true }
        end
        result[#result + 1] = { 0, 0, 0, true }
        return { buffer = buffer, name = api.nvim_buf_get_name(buffer), current = tree.seq_cur, states = result }
        """#
}
