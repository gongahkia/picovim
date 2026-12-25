import Foundation

/// What lazy.nvim, vim-plug, Neovim's `vim.pack` and mason report about installed
/// plugins and tools, for the native Packages panel. A hint only: the
/// managers stay the source of truth and their own windows keep working.
package struct PackageSnapshot: Sendable, Equatable {
    package enum Manager: String, Sendable, CaseIterable { case lazy, plug, pack, mason }

    package struct Plugin: Sendable, Equatable {
        package let manager: Manager
        package let name: String
        package let installed: Bool
        package let loaded: Bool
        /// Loaded on demand, by command, event, key or file type.
        package let onDemand: Bool
        /// The short commit, empty when unknown.
        package let commit: String
        /// The commit a checked update would move to, empty when up to date.
        package let update: String
        /// A task such as an install or update is running.
        package let working: Bool
        /// The most recent task error, empty when none.
        package let error: String
        package let source: String
        /// On disk but no longer in the user's configuration, so Clean and
        /// Sync delete it.
        package let unused: Bool
        /// What a checked update brings, newest first, one commit a line.
        package let changes: String

        package init(
            manager: Manager, name: String, installed: Bool, loaded: Bool, onDemand: Bool, commit: String,
            update: String, working: Bool, error: String, source: String, unused: Bool = false, changes: String = ""
        ) {
            self.manager = manager
            self.name = name
            self.installed = installed
            self.loaded = loaded
            self.onDemand = onDemand
            self.commit = commit
            self.update = update
            self.working = working
            self.error = error
            self.source = source
            self.unused = unused
            self.changes = changes
        }
    }

    package struct Tool: Sendable, Equatable {
        package let name: String
        package let installed: Bool
        package let version: String
        package let latest: String
        package let installing: Bool
        package let categories: [String]
        /// Why the last install from this panel failed, empty when it did not.
        package let error: String

        package init(
            name: String, installed: Bool, version: String, latest: String, installing: Bool, categories: [String],
            error: String = ""
        ) {
            self.name = name
            self.installed = installed
            self.version = version
            self.latest = latest
            self.installing = installing
            self.categories = categories
            self.error = error
        }

        package var outdated: Bool { installed && !latest.isEmpty && !version.isEmpty && version != latest }
    }

    package var managers: Set<Manager> = []
    package var plugins: [Plugin] = []
    package var tools: [Tool] = []

    package init() {}

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("package snapshot") }
        for name in try info["managers"]?.elements() ?? [] {
            if let manager = Manager(rawValue: try name.text) { managers.insert(manager) }
        }
        for item in try info["plugins"]?.elements() ?? [] {
            guard case .map(let p) = item, let manager = Manager(rawValue: try p["manager"]?.text ?? "") else {
                continue
            }
            plugins.append(
                Plugin(
                    manager: manager, name: try p["name"]?.text ?? "", installed: p["installed"] == .bool(true),
                    loaded: p["loaded"] == .bool(true), onDemand: p["lazy"] == .bool(true),
                    commit: try p["commit"]?.text ?? "", update: try p["update"]?.text ?? "",
                    working: p["working"] == .bool(true), error: try p["error"]?.text ?? "",
                    source: try p["source"]?.text ?? "", unused: p["unused"] == .bool(true),
                    changes: try p["changes"]?.text ?? ""))
            if plugins.count >= 2000 { break }
        }
        for item in try info["tools"]?.elements() ?? [] {
            guard case .map(let t) = item else { continue }
            tools.append(
                Tool(
                    name: try t["name"]?.text ?? "", installed: t["installed"] == .bool(true),
                    version: try t["version"]?.text ?? "", latest: try t["latest"]?.text ?? "",
                    installing: t["installing"] == .bool(true),
                    categories: try (t["categories"]?.elements() ?? []).map { try $0.text },
                    error: try t["error"]?.text ?? ""))
            if tools.count >= 2000 { break }
        }
    }
}

/// An action run through the manager's own Lua functions, with its own
/// window kept closed. Errors appear as one Neovim message.
package enum PackageAction: Sendable, Equatable {
    case check, updateAll, sync, clean
    case update(plugin: String)
    /// lazy.nvim's own install, for a plugin not on disk yet.
    case installPlugin(String)
    case packUpdate
    /// vim-plug's own commands, which show their progress in its window.
    case plugInstall
    case plugUpdate(plugin: String = "")
    case install(tool: String)
    case updateTool(String)
    case uninstall(tool: String)

    var arguments: [Value] {
        switch self {
        case .check: [.string("check"), .string("")]
        case .updateAll: [.string("update"), .string("")]
        case .sync: [.string("sync"), .string("")]
        case .clean: [.string("clean"), .string("")]
        case .update(let plugin): [.string("update"), .string(plugin)]
        case .installPlugin(let plugin): [.string("lazy_install"), .string(plugin)]
        case .packUpdate: [.string("pack_update"), .string("")]
        case .plugInstall: [.string("plug_install"), .string("")]
        case .plugUpdate(let plugin): [.string("plug_update"), .string(plugin)]
        case .install(let tool): [.string("install"), .string(tool)]
        case .updateTool(let tool): [.string("install"), .string(tool)]
        case .uninstall(let tool): [.string("uninstall"), .string(tool)]
        }
    }
}

extension NeovimSession {
    /// Asking mason about its tools holds Neovim up for tens of milliseconds,
    /// so leave `tools` out unless they are on show.
    package func packageSnapshot(tools: Bool = true) async throws -> PackageSnapshot {
        try PackageSnapshot(
            try await rpc.call("nvim_exec_lua", [.string(Self.snapshotScript), .array([.bool(tools)])]))
    }

    package func runPackage(_ action: PackageAction) async throws {
        let arguments = action.arguments
        guard case .string(let name) = arguments[1], !name.contains("\0"), name.utf8.count <= 256 else {
            throw NeovimError.incompatible("Package name is too long")
        }
        try await rpc.call("nvim_exec_lua", [.string(Self.actionScript), .array(arguments)])
    }

    private static let snapshotScript = #"""
        local want_tools = ...
        local managers, plugins, tools = {}, {}, {}
        local function short(info) return info and info.commit and info.commit:sub(1, 7) or '' end

        local ok_lazy, lazy = pcall(require, 'lazy')
        if ok_lazy and type(lazy.plugins) == 'function' then
          local ok_list, list = pcall(lazy.plugins)
          if ok_list then
            table.insert(managers, 'lazy')
            local ok_git, git = pcall(require, 'lazy.manage.git')
            for _, p in ipairs(list) do
              if #plugins >= 2000 then break end
              local state = p._ or {}
              local info = ok_git and state.installed and p.dir and git.info(p.dir) or nil
              local failed, running, changes = '', state.working == true, ''
              for _, task in ipairs(state.tasks or {}) do
                local ok_run, is_running = pcall(task.running, task)
                if ok_run and is_running then running = true end
                local ok_err, has = pcall(task.has_errors, task)
                if ok_err and has then
                  local ok_out, out = pcall(task.output, task, vim.log.levels.ERROR)
                  failed = ok_out and tostring(out):gsub('\n.*', '') or 'failed'
                end
                if task.name == 'log' and state.updates then
                  local ok_out, out = pcall(task.output, task)
                  changes = ok_out and vim.trim(tostring(out)):sub(1, 4000) or ''
                end
              end
              table.insert(plugins, {
                manager = 'lazy', name = p.name or '', installed = state.installed == true,
                loaded = state.loaded ~= nil, lazy = p.lazy == true,
                commit = short(info), update = state.updates and short(state.updates.to) or '',
                working = running,
                error = failed, source = p.url or p.dir or '', changes = changes,
              })
            end
            local ok_config, config = pcall(require, 'lazy.core.config')
            for _, p in ipairs(ok_config and config.to_clean or {}) do
              table.insert(plugins, {
                manager = 'lazy', name = p.name or '', installed = true, loaded = false, lazy = false, commit = '',
                update = '', working = false, error = '', source = p.dir or '', unused = true,
              })
            end
          end
        end

        if type(vim.g.plugs) == 'table' and vim.fn.exists(':PlugUpdate') == 2 then
          table.insert(managers, 'plug')
          local paths = {}
          for _, path in ipairs(vim.opt.runtimepath:get()) do paths[(vim.fs.normalize(path):gsub('/$', ''))] = true end
          -- The commit checked out, without running Git for every plugin.
          local function read(path)
            local file = io.open(path)
            local text = file and file:read('*l') or ''
            if file then file:close() end
            return text or ''
          end
          for name, spec in vim.spairs(vim.g.plugs) do
            if #plugins >= 2000 then break end
            local dir = vim.fs.normalize(spec.dir or ''):gsub('/$', '')
            local head = read(dir .. '/.git/HEAD')
            local ref = head:match('^ref: (.+)')
            local commit = ref and read(dir .. '/.git/' .. ref) or head
            table.insert(plugins, {
              manager = 'plug', name = name, installed = vim.uv.fs_stat(dir) ~= nil,
              loaded = paths[spec.rtp and spec.rtp ~= '' and dir .. '/' .. spec.rtp or dir] == true,
              lazy = spec['on'] ~= nil or spec['for'] ~= nil, commit = commit:sub(1, 7), update = '', working = false,
              error = '', source = (spec.uri or spec.dir or ''):gsub('git::@', ''),
            })
          end
        end

        if type(vim.pack) == 'table' and type(vim.pack.get) == 'function' then
          local ok_pack, list = pcall(vim.pack.get, nil, {info = false})
          if ok_pack then
            table.insert(managers, 'pack')
            for _, p in ipairs(list) do
              if #plugins >= 2000 then break end
              local spec = p.spec or {}
              table.insert(plugins, {
                manager = 'pack', name = spec.name or '', installed = true, loaded = p.active == true,
                lazy = false, commit = (p.rev or ''):sub(1, 7), update = '', working = false, error = '',
                source = spec.src or '',
              })
            end
          end
        end

        local ok_mason, registry = false, nil
        if want_tools then ok_mason, registry = pcall(require, 'mason-registry') end
        if ok_mason and type(registry.get_all_packages) == 'function' then
          table.insert(managers, 'mason')
          local ok_all, all = pcall(registry.get_all_packages)
          for _, pkg in ipairs(ok_all and all or {}) do
            if #tools >= 2000 then break end
            local installed = pkg:is_installed()
            local version = installed and (pkg:get_installed_version() or '') or ''
            local ok_latest, latest = pcall(pkg.get_latest_version, pkg)
            table.insert(tools, {
              name = pkg.name, installed = installed, version = version,
              latest = ok_latest and latest or '', installing = pkg:is_installing(),
              categories = (pkg.spec and pkg.spec.categories) or {},
              error = (_G.__picovim_mason_errors or {})[pkg.name] or '',
            })
          end
        end
        return {managers = managers, plugins = plugins, tools = tools}
        """#

    private static let actionScript = #"""
        local action, name = ...
        vim.schedule(function()
          local ok, err = pcall(function()
            if action == 'pack_update' then
              vim.pack.update(nil, {force = true})
            elseif action == 'plug_install' then
              vim.cmd('PlugInstall')
            elseif action == 'plug_update' then
              vim.cmd('PlugUpdate ' .. vim.fn.fnameescape(name))
            elseif action == 'install' or action == 'uninstall' then
              local pkg = require('mason-registry').get_package(name)
              if action == 'install' then
                -- mason's own notice needs its window loaded.
                _G.__picovim_mason_errors = _G.__picovim_mason_errors or {}
                _G.__picovim_mason_errors[name] = nil
                pkg:install({}, function(success, reason)
                  if success then return end
                  local text = vim.trim(tostring(reason or '')):gsub('\n.*', '')
                  _G.__picovim_mason_errors[name] = text ~= '' and text:sub(1, 300) or 'Could not install'
                end)
              else
                pkg:uninstall()
              end
            else
              local opts = {show = false}
              if name ~= '' then opts.plugins = {name} end
              require('lazy')[action == 'lazy_install' and 'install' or action](opts)
            end
          end)
          if not ok then
            -- One short line without Lua's file and line, so it never waits for Enter.
            local message = 'Packages: ' .. tostring(err):gsub('\n.*', ''):gsub('^.-:%d+: ', '')
            local width = math.max(20, vim.o.columns - 12)
            if #message > width then message = message:sub(1, width - 1) .. '…' end
            vim.api.nvim_echo({{message, 'ErrorMsg'}}, true, {})
          end
        end)
        """#
}
