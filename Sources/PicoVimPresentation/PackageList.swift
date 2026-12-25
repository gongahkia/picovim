import PicoVimCore

/// The rows the Packages panel shows for one snapshot, section and search.
package struct PackageList: Equatable {
    package enum Section: String, CaseIterable, Sendable {
        case plugins = "Plugins"
        case tools = "Tools"
    }

    package enum Status: Equatable, Sendable {
        case working
        case failed(String)
        case update(String)
        case installing
        case outdated(from: String, to: String)
        case loaded, onDemand, notLoaded, notInstalled
        case installed(String)
        /// Clean deletes it.
        case unused

        /// Short text for the status chip.
        package var label: String {
            switch self {
            case .working: "Working…"
            case .failed: "Error"
            case .update(let commit): "Update → \(commit)"
            case .installing: "Installing…"
            case .outdated(_, let to): "Update → \(to)"
            case .loaded: "Loaded"
            case .onDemand: "On demand"
            case .notLoaded: "Not loaded"
            case .notInstalled: "Not installed"
            case .installed(let version): version.isEmpty ? "Installed" : version
            case .unused: "Not in your config"
            }
        }

        /// Needs attention: listed first and counted in the summary.
        package var isNotable: Bool {
            switch self {
            case .working, .failed, .update, .installing, .outdated, .unused: true
            default: false
            }
        }
    }

    package struct Row: Equatable, Sendable {
        package let id: String
        package let title: String
        /// The manager, and a commit, source or categories.
        package let detail: String
        package let status: Status
        /// What an update brings, for the row's tooltip.
        package let changes: String
        /// The row's button, if any.
        package let action: (title: String, action: PackageAction, destructive: Bool)?

        package static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.id == rhs.id && lhs.title == rhs.title && lhs.detail == rhs.detail && lhs.status == rhs.status
                && lhs.changes == rhs.changes
                && lhs.action?.title == rhs.action?.title && lhs.action?.action == rhs.action?.action
        }
    }

    package let rows: [Row]
    /// For example "24 plugins · 2 updates · 1 error".
    package let summary: String
    /// Rows hidden until a search, such as tools mason can install.
    package let hidden: Int

    package init(_ snapshot: PackageSnapshot, section: Section, query: String = "") {
        let query = query.trimmingCharacters(in: .whitespaces)
        switch section {
        case .plugins:
            let all = snapshot.plugins.map(Self.row)
            rows = Self.order(all, query: query)
            hidden = 0
            let updates = all.filter { if case .update = $0.status { true } else { false } }.count
            let errors = all.filter { if case .failed = $0.status { true } else { false } }.count
            summary = Self.join([
                Self.count(all.count, "plugin"), updates > 0 ? Self.count(updates, "update") : "",
                errors > 0 ? Self.count(errors, "error") : "",
            ])
        case .tools:
            let all = snapshot.tools.map(Self.row)
            // mason knows hundreds of tools. Show installed ones, and the rest on
            // search or when nothing is installed yet.
            let anyInstalled = all.contains { $0.status != .notInstalled }
            let visible = query.isEmpty && anyInstalled ? all.filter { $0.status != .notInstalled } : all
            rows = Self.order(visible, query: query)
            hidden = query.isEmpty ? all.count - visible.count : 0
            let installed = snapshot.tools.filter(\.installed).count
            let updates = snapshot.tools.filter(\.outdated).count
            summary = Self.join([
                "\(installed) installed", updates > 0 ? Self.count(updates, "update") : "",
            ])
        }
    }

    private static func row(_ plugin: PackageSnapshot.Plugin) -> Row {
        // lazy.nvim's own order: a failed task outranks one still working.
        let status: Status
        if !plugin.error.isEmpty {
            status = .failed(plugin.error)
        } else if plugin.working {
            status = .working
        } else if !plugin.update.isEmpty {
            status = .update(plugin.update)
        } else if plugin.unused {
            status = .unused
        } else if !plugin.installed {
            status = .notInstalled
        } else if plugin.loaded {
            status = .loaded
        } else if plugin.onDemand {
            status = .onDemand
        } else {
            status = .notLoaded
        }
        let manager = [.pack: "vim.pack", .plug: "vim-plug"][plugin.manager] ?? "lazy.nvim"
        // A failure is the most useful detail, so it replaces the commit and source.
        // An update shows what it brings, and whether it breaks something.
        let log = plugin.update.isEmpty ? [] : plugin.changes.split(separator: "\n")
        let detail =
            if !plugin.error.isEmpty {
                join([manager, plugin.error])
            } else if plugin.unused {
                join([manager, "Clean and Sync delete it"])
            } else if let latest = log.first {
                join([
                    log.contains { $0.contains("!:") } ? "Breaking changes" : "", count(log.count, "commit"),
                    String(latest),
                ])
            } else {
                join([manager, plugin.commit, shortSource(plugin.source)])
            }
        var action: (String, PackageAction, Bool)?
        if plugin.manager == .lazy, case .update = status { action = ("Update", .update(plugin: plugin.name), false) }
        if plugin.manager == .lazy, status == .notInstalled {
            action = ("Install", .installPlugin(plugin.name), false)
        }
        if plugin.manager == .plug, plugin.installed { action = ("Update", .plugUpdate(plugin: plugin.name), false) }
        return Row(
            id: "\(plugin.manager.rawValue)/\(plugin.name)", title: plugin.name, detail: detail, status: status,
            changes: plugin.changes,
            action: action)
    }

    private static func row(_ tool: PackageSnapshot.Tool) -> Row {
        let status: Status =
            if tool.installing { .installing } else if !tool.error.isEmpty { .failed(tool.error) } else if tool.outdated
            {
                .outdated(from: tool.version, to: tool.latest)
            } else if tool.installed { .installed(tool.version) } else { .notInstalled }
        let action: (String, PackageAction, Bool)? =
            switch status {
            case .installing: nil
            case .outdated: ("Update", .updateTool(tool.name), false)
            case .failed: ("Try Again", .install(tool: tool.name), false)
            case .notInstalled: ("Install", .install(tool: tool.name), false)
            default: ("Uninstall", .uninstall(tool: tool.name), true)
            }
        return Row(
            id: "mason/\(tool.name)", title: tool.name,
            detail: join(["mason"] + (tool.error.isEmpty ? tool.categories : [tool.error])),
            status: status, changes: "",
            action: action)
    }

    /// Search order, or notable rows first, then by name.
    private static func order(_ rows: [Row], query: String) -> [Row] {
        if !query.isEmpty { return PaletteSearch.rank(rows, query: query) { $0.title + " " + $0.detail } }
        return rows.sorted {
            if $0.status.isNotable != $1.status.isNotable { return $0.status.isNotable }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private static func shortSource(_ source: String) -> String {
        guard let range = source.range(of: "github.com/") else { return "" }
        let name = source[range.upperBound...]
        return String(name.hasSuffix(".git") ? name.dropLast(4) : name)
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
    private static func join(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " · ") }

    package static func == (lhs: PackageList, rhs: PackageList) -> Bool {
        lhs.rows == rhs.rows && lhs.summary == rhs.summary && lhs.hidden == rhs.hidden
    }
}
