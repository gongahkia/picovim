public struct Capabilities: Sendable {
    public let channel: Int
    public let version: String
    public let apiLevel: Int
    public let uiOptions: Set<String>
    let bufferType: Int8
    let supportsFocus: Bool

    static let requiredMethods: Set<String> = [
        "nvim_set_client_info", "nvim_ui_attach", "nvim_ui_try_resize", "nvim_input", "nvim_input_mouse", "nvim_paste",
        "nvim_command", "nvim_get_mode", "nvim_exec_lua", "nvim_list_bufs", "nvim_buf_get_name",
        "nvim_buf_get_lines", "nvim_buf_attach", "nvim_buf_detach", "nvim_win_get_buf",
        "nvim_win_set_buf", "nvim_win_get_position", "nvim_win_get_width", "nvim_win_get_height",
        "nvim_list_tabpages", "nvim_get_current_tabpage", "nvim_set_current_tabpage",
        "nvim_tabpage_list_wins", "nvim_tabpage_get_win",
    ]
    static let requiredEvents: Set<String> = [
        "grid_resize", "grid_clear", "grid_line", "grid_cursor_goto", "grid_scroll", "flush",
    ]

    init(_ response: Value) throws {
        let info = try response.elements(2)
        channel = try info[0].number
        guard channel > 0, case .map(let metadata) = info[1],
            case .map(let version) = metadata["version"],
            case .int(let major) = version["major"], case .int(let minor) = version["minor"],
            case .int(let patch) = version["patch"], case .int(let level) = version["api_level"],
            case .map(let types) = metadata["types"], case .map(let buffer) = types["Buffer"],
            case .int(let id) = buffer["id"], let bufferType = Int8(exactly: id),
            case .array(let options) = metadata["ui_options"]
        else {
            throw NeovimError.malformed("missing API metadata")
        }
        self.version = "\(major).\(minor).\(patch)"
        self.apiLevel = level
        self.bufferType = bufferType
        self.uiOptions = try Set(options.map { try $0.text })

        func require(_ names: Set<String>, in key: String) throws -> Set<String> {
            guard case .array(let entries) = metadata[key] else {
                throw NeovimError.malformed("missing \(key)")
            }
            let advertised = Set(
                entries.compactMap { entry -> String? in
                    guard case .map(let fields) = entry, case .string(let name) = fields["name"] else { return nil }
                    return name
                })
            let missing = names.subtracting(advertised)
            if !missing.isEmpty {
                throw NeovimError.incompatible("missing \(key): \(missing.sorted().joined(separator: ", "))")
            }
            return advertised
        }

        guard uiOptions.contains("ext_linegrid") else {
            throw NeovimError.incompatible("ext_linegrid is required")
        }
        supportsFocus = try require(Self.requiredMethods, in: "functions").contains("nvim_ui_set_focus")
        _ = try require(Self.requiredEvents, in: "ui_events")
    }

    var attachOptions: Value { attachOptions(multigrid: false) }

    func attachOptions(multigrid: Bool) -> Value {
        var options = ["ext_linegrid": Value.bool(true)]
        if uiOptions.contains("rgb") { options["rgb"] = .bool(true) }
        if multigrid { options["ext_multigrid"] = .bool(true) }
        return .map(options)
    }

    /// Whether this Neovim can send each window as its own grid.
    public var multigrid: Bool { uiOptions.contains("ext_multigrid") }
}
