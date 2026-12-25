/// A run of text in one highlight, as `ext_cmdline` and `ext_messages` send it.
public struct StyledChunk: Sendable, Equatable {
    public let text: String
    /// A `hl_attr_define` ID, resolved through the frame's highlights.
    public let highlight: Int

    public init(_ text: String, highlight: Int = 0) {
        self.text = text
        self.highlight = highlight
    }

    /// `[attr_id, text, hl_id]` from Neovim 0.10, `[attrs, text]` before it.
    static func chunks(_ value: Value) throws -> [StyledChunk] {
        try value.elements().prefix(10_000).map { item in
            let parts = try item.elements(2)
            let highlight: Int = if case .int(let id) = parts[0] { Int(clamping: max(0, id)) } else { 0 }
            return StyledChunk(String(try parts[1].text.prefix(100_000)), highlight: highlight)
        }
    }
}

extension Array where Element == StyledChunk {
    public var text: String { map(\.text).joined() }
}

/// Neovim's command line while PicoVim draws it (`ext_cmdline`).
public struct NeovimCommandLine: Sendable, Equatable {
    public struct Special: Sendable, Equatable {
        public let text: String
        /// Insert before the cursor rather than over the character there.
        public let shift: Bool
    }

    public internal(set) var content: [StyledChunk]
    /// The cursor as a byte offset into the content's UTF-8.
    public internal(set) var position: Int
    /// `:`, `/`, `?`, `=` and so on; empty for `input()`.
    public internal(set) var firstCharacter: String
    /// The `input()` prompt, if any.
    public internal(set) var prompt: String
    public internal(set) var indent: Int
    public internal(set) var level: Int
    /// A pending character such as `^V`'s, shown at the cursor.
    public internal(set) var special: Special?

    public init(
        content: [StyledChunk] = [], position: Int = 0, firstCharacter: String = "", prompt: String = "",
        indent: Int = 0, level: Int = 1, special: Special? = nil
    ) {
        self.content = content
        self.position = position
        self.firstCharacter = firstCharacter
        self.prompt = prompt
        self.indent = indent
        self.level = level
        self.special = special
    }

    public var text: String { content.text }

    /// The cursor as a count of characters, for drawing.
    public var cursorCharacters: Int {
        let bytes = Array(text.utf8)
        let end = Swift.max(0, Swift.min(bytes.count, position))
        return String(decoding: bytes[..<end], as: UTF8.self).count
    }
}

/// One message from `ext_messages`.
public struct ExternalMessage: Sendable, Equatable {
    /// Neovim's kind: "emsg", "echo", "wmsg", "confirm", "list_cmd", "" and so on.
    public let kind: String
    public internal(set) var content: [StyledChunk]
    /// Neovim's ID for a message that may be updated, as text.
    public let id: String
    /// `ExternalScreen.messageRevision` when it was last written.
    public internal(set) var revision = 0

    public init(kind: String, content: [StyledChunk], id: String = "", revision: Int = 0) {
        self.revision = revision
        self.kind = kind
        self.content = content
        self.id = id
    }

    public var text: String { content.text }
    public var isError: Bool { ["emsg", "echoerr", "lua_error", "rpc_error", "shell_err"].contains(kind) }
    public var isWarning: Bool { kind == "wmsg" }
}

/// What `ext_cmdline` and `ext_messages` show, kept on the frame.
public struct ExternalScreen: Sendable, Equatable {
    /// Open command lines by nesting level; the deepest is shown.
    var commandLines: [Int: NeovimCommandLine] = [:]
    public internal(set) var block: [[StyledChunk]] = []
    public internal(set) var messages: [ExternalMessage] = []
    /// Bumps on every `msg_show`, so a repeated message shows again.
    public internal(set) var messageRevision = 0
    public internal(set) var showMode: [StyledChunk] = []
    public internal(set) var showCommand: [StyledChunk] = []
    public internal(set) var ruler: [StyledChunk] = []
    /// The last `:messages` listing, and a revision that bumps when it is asked for.
    public internal(set) var history: [ExternalMessage] = []
    public internal(set) var historyRevision = 0
    /// Neovim's own completion menu, while PicoVim draws it.
    public internal(set) var popup: NeovimPopup?

    public init() {}

    public var commandLine: NeovimCommandLine? { commandLines.max { $0.key < $1.key }?.value }

    mutating func update(_ name: String, _ tuple: Value) throws -> Bool {
        switch name {
        case "cmdline_show":
            let args = try tuple.elements(6)
            let level = try args[5].number
            var prompt = ""
            if case .string(let text) = args[3] { prompt = String(text.prefix(1_000)) }
            // A new command clears the messages, as Neovim's own command line
            // does. A prompt keeps them: confirm() asks after its message.
            if commandLines.isEmpty, prompt.isEmpty, case .string(let first) = args[2], !first.isEmpty {
                messages = []
            }
            commandLines[level] = NeovimCommandLine(
                content: try StyledChunk.chunks(args[0]), position: try args[1].number,
                firstCharacter: try args[2].text, prompt: prompt, indent: Swift.max(0, try args[4].number),
                level: level)
        case "cmdline_pos":
            let args = try tuple.elements(2)
            let level = try args[1].number
            commandLines[level]?.position = try args[0].number
        case "cmdline_special_char":
            let args = try tuple.elements(3)
            let level = try args[2].number
            commandLines[level]?.special = .init(text: try args[0].text, shift: try args[1].flag)
        case "cmdline_hide":
            let args = try tuple.elements(1)
            commandLines[try args[0].number] = nil
        case "cmdline_block_show":
            block = try tuple.elements(1)[0].elements().prefix(1_000).map(StyledChunk.chunks)
        case "cmdline_block_append":
            block.append(try StyledChunk.chunks(tuple.elements(1)[0]))
        case "cmdline_block_hide":
            block = []
        case "msg_show":
            let args = try tuple.elements(3)
            let kind = try args[0].text
            let content = try StyledChunk.chunks(args[1])
            let replaceLast = try args[2].flag
            let append = args.count > 4 && args[4] == .bool(true)
            var id = ""
            if args.count > 5 {
                switch args[5] {
                case .int(let number): id = String(number)
                case .string(let text): id = text
                default: break
                }
            }
            messageRevision += 1
            if kind == "empty" && content.text.isEmpty {
                messages = []
            } else if !id.isEmpty, let index = messages.lastIndex(where: { $0.id == id }) {
                messages[index] = ExternalMessage(kind: kind, content: content, id: id, revision: messageRevision)
            } else if append, !messages.isEmpty {
                messages[messages.count - 1].content += content
                messages[messages.count - 1].revision = messageRevision
            } else if replaceLast, !messages.isEmpty {
                messages[messages.count - 1] = ExternalMessage(
                    kind: kind, content: content, id: id, revision: messageRevision)
            } else {
                messages.append(ExternalMessage(kind: kind, content: content, id: id, revision: messageRevision))
                if messages.count > 200 { messages.removeFirst(messages.count - 200) }
            }
        case "msg_clear":
            messages = []
        case "msg_showmode":
            showMode = try StyledChunk.chunks(tuple.elements(1)[0])
        case "msg_showcmd":
            showCommand = try StyledChunk.chunks(tuple.elements(1)[0])
        case "msg_ruler":
            ruler = try StyledChunk.chunks(tuple.elements(1)[0])
        case "msg_history_show":
            let entries = try tuple.elements(1)[0].elements()
            history = try entries.suffix(5_000).map { entry in
                let parts = try entry.elements(2)
                return ExternalMessage(kind: try parts[0].text, content: try StyledChunk.chunks(parts[1]))
            }
            historyRevision += 1
        case "msg_history_clear":
            history = []
        case "popupmenu_show":
            let args = try tuple.elements(5)
            popup = NeovimPopup(
                items: try args[0].elements().prefix(5_000).map { item in
                    let parts = try item.elements(4)
                    return .init(
                        word: String(try parts[0].text.prefix(1_000)), kind: try parts[1].text,
                        menu: String(try parts[2].text.prefix(1_000)), info: String(try parts[3].text.prefix(20_000)))
                }, selected: try args[1].number, row: try args[2].number, column: try args[3].number,
                grid: try args[4].number)
        case "popupmenu_select":
            popup?.selected = try tuple.elements(1)[0].number
        case "popupmenu_hide":
            popup = nil
        default:
            return false
        }
        return true
    }
}

extension NeovimSession {
    /// Neovim can hand this UI its command line and messages.
    package var supportsExternalMessages: Bool {
        capabilities.uiOptions.contains("ext_cmdline") && capabilities.uiOptions.contains("ext_messages")
    }

    /// Takes Neovim's command line (`ext_cmdline`) and, with `messages`, its
    /// messages and prompts too (`ext_messages`, which implies the command line).
    /// `popup` takes Neovim's own completion menu (`ext_popupmenu`).
    package func setExternal(commandLine: Bool, messages: Bool, popup: Bool = false) async throws {
        guard supportsExternalMessages else { return }
        if capabilities.uiOptions.contains("ext_popupmenu") {
            try await rpc.call("nvim_ui_set_option", [.string("ext_popupmenu"), .bool(popup)])
            // Then the menu lies over no cells: `EditorState` and `covers()`.
            try await rpc.call("nvim_exec_lua", [.string("_G.__picovim_popup = ..."), .array([.bool(popup)])])
            if popup {
                try await rpc.call("nvim_ui_pum_set_height", [.int(CompletionMenu.rows)])
            }
        }
        try await rpc.call("nvim_ui_set_option", [.string("ext_messages"), .bool(messages)])
        try await rpc.call("nvim_ui_set_option", [.string("ext_cmdline"), .bool(commandLine || messages)])
    }

    /// Asks for `:messages`, which arrives as `msg_history_show`.
    package func showMessageHistory() async throws {
        try await rpc.call("nvim_command", [.string("messages")])
    }

    /// Whether noice or Neovim's ui2 already draws the command line and
    /// messages. While `enabled`, a light timer keeps looking, for plugins
    /// that load late, and sends `picovim_extui` once one appears.
    package func watchMessageTakeover(enabled: Bool) async throws -> Bool {
        let reply = try await rpc.call(
            "nvim_exec_lua", [.string(Self.takeoverScript), .array([.int(capabilities.channel), .bool(enabled)])])
        return reply == .bool(true)
    }

    private static let takeoverScript = #"""
        local channel, enabled = ...
        local state = _G.__picovim_extui or {}
        _G.__picovim_extui = state
        if state.timer then
          state.timer:stop()
          state.timer:close()
          state.timer = nil
        end
        local function taken()
          if package.loaded['noice'] then return true end
          local ui2 = package.loaded['vim._core.ui2'] or package.loaded['vim._extui']
          return type(ui2) == 'table' and ui2.cmd ~= nil and (ui2.cfg or {}).enable ~= false
        end
        if not enabled then return false end
        if taken() then return true end
        local timer = vim.uv.new_timer()
        state.timer = timer
        timer:start(500, 500, vim.schedule_wrap(function()
          if state.timer ~= timer or not taken() then return end
          timer:stop()
          timer:close()
          state.timer = nil
          pcall(vim.rpcnotify, channel, 'picovim_extui', { taken = true })
        end))
        return false
        """#
}
