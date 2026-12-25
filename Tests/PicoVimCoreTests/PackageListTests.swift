import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct PackageListTests {
    private func plugin(
        _ name: String, manager: PackageSnapshot.Manager = .lazy, installed: Bool = true, loaded: Bool = false,
        onDemand: Bool = false, update: String = "", working: Bool = false, error: String = ""
    ) -> PackageSnapshot.Plugin {
        .init(
            manager: manager, name: name, installed: installed, loaded: loaded, onDemand: onDemand,
            commit: "abc1234", update: update, working: working, error: error,
            source: "https://github.com/owner/\(name)")
    }

    private func tool(
        _ name: String, installed: Bool = true, version: String = "1.0", latest: String = "1.0",
        installing: Bool = false
    ) -> PackageSnapshot.Tool {
        .init(
            name: name, installed: installed, version: installed ? version : "", latest: latest,
            installing: installing, categories: ["LSP"])
    }

    @Test func pluginsListProblemsAndUpdatesFirstWithStatusAndActions() {
        var snapshot = PackageSnapshot()
        snapshot.plugins = [
            plugin("zeta.nvim", loaded: true), plugin("alpha.nvim", onDemand: true),
            plugin("mid.nvim", update: "def5678"), plugin("bad.nvim", error: "fetch failed"),
            plugin("busy.nvim", working: true), plugin("gone.nvim", installed: false),
            plugin("stuck.nvim", working: true, error: "log failed"),
            plugin("packed", manager: .pack, loaded: true),
        ]
        let list = PackageList(snapshot, section: .plugins)
        #expect(
            list.rows.map(\.title) == [
                "bad.nvim", "busy.nvim", "mid.nvim", "stuck.nvim", "alpha.nvim", "gone.nvim", "packed", "zeta.nvim",
            ])
        #expect(list.rows[0].status == .failed("fetch failed") && list.rows[0].status.label == "Error")
        #expect(list.rows[0].detail == "lazy.nvim · fetch failed", "the failure is on the row, not only a tooltip")
        #expect(list.rows[2].status.label == "Update → def5678")
        #expect(list.rows[2].action?.action == .update(plugin: "mid.nvim"))
        #expect(list.rows[3].status == .failed("log failed"), "a failure outranks working, as in lazy.nvim")
        #expect(list.rows[4].status == .onDemand && list.rows[4].action == nil)
        #expect(list.rows[5].status == .notInstalled)
        #expect(list.rows[6].detail == "vim.pack · abc1234 · owner/packed" && list.rows[6].id == "pack/packed")
        #expect(list.rows[7].detail == "lazy.nvim · abc1234 · owner/zeta.nvim")
        #expect(list.summary == "8 plugins · 1 update · 2 errors")
        #expect(list.rows[5].action?.action == .installPlugin("gone.nvim"))
    }

    @Test func updatesSayWhatTheyBringAndUnusedPluginsAreListed() {
        func plugin(_ name: String, update: String = "", unused: Bool = false, changes: String = "")
            -> PackageSnapshot.Plugin
        {
            .init(
                manager: .lazy, name: name, installed: true, loaded: false, onDemand: false, commit: "abc1234",
                update: update, working: false, error: "", source: "", unused: unused, changes: changes)
        }
        var snapshot = PackageSnapshot()
        snapshot.plugins = [
            plugin(
                "new", update: "def5678",
                changes: "def5678 feat!: drop old keys (1 day ago)\n1234567 fix: a (2 days ago)"),
            plugin("old", unused: true),
        ]
        snapshot.tools = [
            .init(
                name: "ruff", installed: false, version: "", latest: "", installing: false, categories: [],
                error: "no network")
        ]
        let rows = PackageList(snapshot, section: .plugins).rows
        #expect(rows[0].detail == "Breaking changes · 2 commits · def5678 feat!: drop old keys (1 day ago)")
        #expect(rows[1].status == .unused && rows[1].status.isNotable && rows[1].action == nil)
        let tool = PackageList(snapshot, section: .tools).rows[0]
        #expect(tool.status == .failed("no network") && tool.action?.title == "Try Again")
    }

    @Test func toolsShowInstalledUntilASearchFindsTheRest() {
        var snapshot = PackageSnapshot()
        snapshot.tools = [
            tool("stylua", installed: false, latest: "2.0"),
            tool("lua-language-server", version: "3.9", latest: "3.10"),
            tool("pyright"), tool("ruff", installed: false, installing: true),
        ]
        let list = PackageList(snapshot, section: .tools)
        #expect(list.rows.map(\.title) == ["lua-language-server", "ruff", "pyright"])
        #expect(list.hidden == 1 && list.summary == "2 installed · 1 update")
        #expect(list.rows[0].status == .outdated(from: "3.9", to: "3.10"))
        #expect(list.rows[0].action?.action == .updateTool("lua-language-server"))
        #expect(list.rows[1].status == .installing && list.rows[1].action == nil)
        #expect(list.rows[2].status.label == "1.0" && list.rows[2].action?.title == "Uninstall")
        #expect(list.rows[2].action?.destructive == true)
        let search = PackageList(snapshot, section: .tools, query: "styl")
        #expect(search.rows.map(\.title) == ["stylua"] && search.hidden == 0)
        #expect(search.rows[0].action?.action == .install(tool: "stylua"))
        // Before the first install every tool is listed.
        snapshot.tools = [tool("stylua", installed: false, latest: "2.0"), tool("ruff", installed: false)]
        let fresh = PackageList(snapshot, section: .tools)
        #expect(fresh.rows.map(\.title) == ["ruff", "stylua"] && fresh.hidden == 0 && fresh.summary == "0 installed")
    }

    @Test func emptySnapshotsSummariseWithoutRows() {
        let plugins = PackageList(PackageSnapshot(), section: .plugins)
        #expect(plugins.rows.isEmpty && plugins.summary == "0 plugins")
        let tools = PackageList(PackageSnapshot(), section: .tools)
        #expect(tools.rows.isEmpty && tools.summary == "0 installed" && tools.hidden == 0)
    }
}
