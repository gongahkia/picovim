/// What the login shell reported last time, so Neovim can start before the
/// shell has answered again. Only well-known variables that hold paths and
/// preferences are kept. Any other variable may hold a secret: its value is
/// never kept, and its presence means the next launch waits for the shell.
public struct RememberedEnvironment: Equatable, Sendable {
    public let variables: [String: String]

    static let kept: Set<String> = [
        "PATH", "MANPATH", "INFOPATH", "FPATH", "EDITOR", "VISUAL", "PAGER", "MANPAGER", "LANG", "SHELL",
        "NVIM_APPNAME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_DATA_DIRS",
        "XDG_CONFIG_DIRS", "XDG_BIN_HOME", "JAVA_HOME", "ANDROID_HOME", "GOPATH", "GOROOT", "GOBIN", "CARGO_HOME",
        "RUSTUP_HOME", "BUN_INSTALL", "PNPM_HOME", "NVM_DIR", "PYENV_ROOT", "RBENV_ROOT", "ASDF_DIR",
        "ASDF_DATA_DIR", "VOLTA_HOME", "DENO_INSTALL", "HOMEBREW_PREFIX", "HOMEBREW_CELLAR", "HOMEBREW_REPOSITORY",
        "ZDOTDIR", "DOTNET_ROOT",
    ]
    /// Bookkeeping of prompts and version managers that a Neovim
    /// configuration has no use for. Not kept, and not worth waiting for.
    static let ignored: Set<String> = [
        "DBUS_SESSION_BUS_ADDRESS", "LS_COLORS", "LSCOLORS", "CLICOLOR", "NVM_BIN", "NVM_INC", "NVM_CD_FLAGS",
        "PYENV_SHELL", "RBENV_SHELL", "CONDA_SHLVL", "P9K_SSH", "P9K_TTY",
    ]
    static let ignoredPrefixes = ["FNM_", "STARSHIP_"]
    /// macOS's own notes about a process. They differ between an app and the
    /// shell it runs, whatever the shell's startup files do.
    static let system: Set<String> = [
        "XPC_FLAGS", "XPC_SERVICE_NAME", "OSLogRateLimit", "COMMAND_MODE", "SECURITYSESSIONID",
        "__CFBundleIdentifier", "__CF_USER_TEXT_ENCODING",
    ]

    public init(variables: [String: String]) { self.variables = variables }

    /// `inherited` is what the app started with, `captured` what the shell
    /// added to it. Nil when the shell set a variable that isn't known.
    public init?(inherited: [String: String], captured: [String: String]) {
        var kept: [String: String] = [:]
        for (name, value) in captured
        where inherited[name] != value && !ShellEnvironment.transient.contains(name) && !Self.system.contains(name) {
            if Self.kept.contains(name) || name.hasPrefix("LC_") {
                kept[name] = value
            } else if !Self.ignored.contains(name), !Self.ignoredPrefixes.contains(where: name.hasPrefix) {
                return nil
            }
        }
        guard kept["PATH"] != nil else { return nil }
        variables = kept
    }

    /// The variables that differ once the shell has answered: what Neovim was
    /// started with, if anything, and what it should have.
    public static func changes(started: [String: String], fresh: [String: String]) -> [Change] {
        fresh.filter { started[$0.key] != $0.value }.map {
            Change(name: $0.key, started: started[$0.key], fresh: $0.value)
        }.sorted { $0.name < $1.name }
    }

    public struct Change: Equatable, Sendable {
        public let name: String
        public let started: String?
        public let fresh: String
    }
}

extension NeovimSession {
    /// Bring a running Neovim's environment up to date. A variable that the
    /// configuration has set since stays as it is; a list it added to, as
    /// mason.nvim does to PATH, keeps the additions.
    package func adopt(_ changes: [RememberedEnvironment.Change]) async throws {
        guard !changes.isEmpty else { return }
        let items = changes.map { change in
            Value.array([
                .string(change.name), change.started.map(Value.string) ?? .bool(false), .string(change.fresh),
            ])
        }
        _ = try await rpc.call(
            "nvim_exec_lua",
            [
                .string(
                    """
                    for _, change in ipairs(...) do
                      local name, started, fresh = change[1], change[2] or nil, change[3]
                      local now = vim.env[name]
                      if now == started then
                        vim.env[name] = fresh
                      elseif now and started and started ~= '' then
                        local first, last = now:find(started, 1, true)
                        if first then vim.env[name] = now:sub(1, first - 1) .. fresh .. now:sub(last + 1) end
                      end
                    end
                    """), .array([.array(items)]),
            ])
    }
}
