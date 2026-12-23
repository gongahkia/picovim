import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

/// The Packages snapshot and actions against a real Neovim. lazy.nvim and
/// mason are replaced with stub modules that behave like their public APIs,
/// so the test stays offline. PinnedPluginTests covers the real plugins.
struct PackageTests {
    private static let stubs = """
        _G.calls = {}
        local function task(error_text)
          return {has_errors = function() return error_text ~= nil end,
                  output = function() return error_text .. '\\nmore detail' end}
        end
        package.preload['lazy'] = function()
          local M = {}
          function M.plugins()
            return {
              {name = 'oil.nvim', url = 'https://github.com/stevearc/oil.nvim', dir = '/tmp/oil', lazy = true,
               _ = {installed = true}},
              {name = 'telescope.nvim', url = 'https://github.com/nvim-telescope/telescope.nvim',
               _ = {installed = true, loaded = {start = 'start'}, updates = {from = {commit = 'aaaaaaa1'},
                    to = {commit = 'bbbbbbb2222'}}}},
              {name = 'broken.nvim', _ = {installed = false, working = true, tasks = {task('fetch failed')}}},
            }
          end
          for _, name in ipairs({'check', 'update', 'sync', 'clean'}) do
            M[name] = function(opts)
              table.insert(_G.calls, {name, opts.show, opts.plugins and opts.plugins[1] or ''})
            end
          end
          return M
        end
        package.preload['lazy.manage.git'] = function()
          return {info = function(dir) return {commit = '1234567890abcdef'} end}
        end
        local function pkg(name, installed, version, latest, installing)
          return {name = name, spec = {categories = {'LSP'}},
            is_installed = function() return installed end,
            get_installed_version = function() return version end,
            get_latest_version = function() return latest end,
            is_installing = function() return installing end,
            install = function() table.insert(_G.calls, {'install', name}) end,
            uninstall = function() table.insert(_G.calls, {'uninstall', name}) end}
        end
        package.preload['mason-registry'] = function()
          local all = {pkg('lua-language-server', true, '3.9.0', '3.10.0', false),
                       pkg('stylua', false, nil, '2.0.0', true)}
          return {get_all_packages = function() return all end,
                  get_package = function(name)
                    for _, p in ipairs(all) do if p.name == name then return p end end
                    error('Cannot find package "' .. name .. '".')
                  end}
        end
        """

    @Test func snapshotReadsLazyPackAndMasonThroughTheirPublicAPIs() async throws {
        try await withEditor(config: Self.stubs) { editor in
            let snapshot = try await editor.packageSnapshot()
            #expect(snapshot.managers.isSuperset(of: [.lazy, .mason]))
            let lazy = snapshot.plugins.filter { $0.manager == .lazy }
            #expect(lazy.map(\.name) == ["oil.nvim", "telescope.nvim", "broken.nvim"])
            #expect(lazy[0].installed && !lazy[0].loaded && lazy[0].onDemand && lazy[0].commit == "1234567")
            #expect(lazy[1].loaded && !lazy[1].onDemand && lazy[1].update == "bbbbbbb")
            #expect(lazy[2].working && !lazy[2].installed && lazy[2].error == "fetch failed" && lazy[2].commit.isEmpty)
            #expect(lazy[0].source == "https://github.com/stevearc/oil.nvim")
            let tools = snapshot.tools
            #expect(tools.map(\.name) == ["lua-language-server", "stylua"])
            #expect(tools[0].installed && tools[0].version == "3.9.0" && tools[0].outdated)
            #expect(!tools[1].installed && tools[1].installing && !tools[1].outdated)
            #expect(tools[0].categories == ["LSP"])
        }
    }

    @Test func actionsCallTheManagersOwnFunctionsWithTheirWindowClosed() async throws {
        try await withEditor(config: Self.stubs) { editor in
            for action: PackageAction in [
                .check, .updateAll, .update(plugin: "oil.nvim"), .sync, .clean, .install(tool: "stylua"),
                .uninstall(tool: "lua-language-server"),
            ] {
                try await editor.runPackage(action)
            }
            let calls = try await editor.lua(
                "vim.wait(2000, function() return #_G.calls == 7 end, 10); return vim.json.encode(_G.calls)")
            guard case .string(let json) = calls else { throw NeovimError.malformed("calls") }
            #expect(
                json
                    == #"[["check",false,""],["update",false,""],["update",false,"oil.nvim"],["sync",false,""],"#
                    + #"["clean",false,""],["install","stylua"],["uninstall","lua-language-server"]]"#)
            // An unknown tool is one short message without Lua's location, never a hit-enter prompt.
            try await editor.runPackage(.install(tool: "missing-tool"))
            let message = try await editor.lua(
                """
                local last = ''
                vim.wait(2000, function()
                  last = vim.fn.execute('messages'):match('[^\\n]*$')
                  return last:find('^Packages: ') ~= nil
                end, 10)
                return last
                """)
            guard case .string(let text) = message else { throw NeovimError.malformed("errmsg") }
            #expect(text.hasPrefix("Packages: Cannot find package") && text.contains("missing-tool"), "\(text)")
            #expect(try await editor.awaitingPromptInput() == false)
        }
    }

    @Test func masonIsOnlyAskedWhenItsToolsAreOnShow() async throws {
        try await withEditor { editor in
            _ = try await editor.rpc.call(
                "nvim_exec_lua",
                [
                    .string(
                        """
                        _G.asked = 0
                        package.loaded['mason-registry'] = {
                          get_all_packages = function() _G.asked = _G.asked + 1; return {} end,
                        }
                        """), .array([]),
                ])
            let plugins = try await editor.packageSnapshot(tools: false)
            #expect(!plugins.managers.contains(.mason) && plugins.tools.isEmpty)
            var asked = try await editor.rpc.call("nvim_exec_lua", [.string("return _G.asked"), .array([])])
            #expect(asked == .int(0))
            #expect(try await editor.packageSnapshot().managers.contains(.mason))
            asked = try await editor.rpc.call("nvim_exec_lua", [.string("return _G.asked"), .array([])])
            #expect(asked == .int(1))
        }
    }

    @Test func withoutManagersTheSnapshotIsEmptyNotAnError() async throws {
        try await withEditor { editor in
            let snapshot = try await editor.packageSnapshot()
            #expect(!snapshot.managers.contains(.lazy) && !snapshot.managers.contains(.mason))
            #expect(snapshot.plugins.allSatisfy { $0.manager == .pack } && snapshot.tools.isEmpty)
        }
    }
}
