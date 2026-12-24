import Foundation
import IsolatedNeovim
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct LaunchOptionsTests {
    private func parse(_ arguments: [String], in directory: String = "/work", folders: Set<String> = []) throws
        -> LaunchOptions
    {
        try LaunchOptions.parse(arguments, workingDirectory: directory) { folders.contains($0) }
    }

    @Test func filesBecomeAbsoluteAndFollowStartupCommands() throws {
        let options = try parse(["+42", "-O", "src/../a b.txt", "./c.txt", "/abs/d", "-c", "set nu", "-O"])
        #expect(options.files == ["/work/a b.txt", "/work/c.txt", "/abs/d"])
        #expect(options.editorOptions == ["+42", "-O", "-c", "set nu"])
        #expect(
            options.neovimArguments == ["+42", "-O", "-c", "set nu", "--", "/work/a b.txt", "/work/c.txt", "/abs/d"])
        #expect(options.directory == "/work")
        #expect(options.mode == .normal && options.tabs == nil && !options.wait)
    }

    @Test func doubleDashMakesOptionLikeNamesFiles() throws {
        let options = try parse(["--", "-R", "+notes", "--tabs"])
        #expect(options.files == ["/work/-R", "/work/+notes", "/work/--tabs"])
        #expect(options.editorOptions.isEmpty && options.tabs == nil)
        #expect(options.neovimArguments == ["--", "/work/-R", "/work/+notes", "/work/--tabs"])
    }

    @Test func directoriesSetTheWorkingDirectory() throws {
        #expect(try parse(["project"], folders: ["/work/project"]).directory == "/work/project")
        #expect(try parse(["project", "x"], folders: ["/work/project"]).directory == "/work")
        #expect(try parse(["--cwd", "../elsewhere", "a"]).directory == "/elsewhere")
        // Finder and LaunchServices start apps in /.
        #expect(try parse(["/p/q/file.txt"], in: "/").directory == "/p/q")
        #expect(try parse([], in: "/").directory == nil)
        #expect(LaunchOptions.opening(["/p/dir"]) { $0 == "/p/dir" }.directory == "/p/dir")
        #expect(LaunchOptions.opening(["/p/dir/f", "/z"]) { _ in false }.directory == "/p/dir")
    }

    @Test func flagsAndModes() throws {
        let wait = try parse(["-f", "--tabs", "a"])
        #expect(wait.wait && wait.tabs == .tabs)
        #expect(try parse(["--wait"]).wait)
        #expect(try parse(["--smoke-test", "--no-tabs"]).mode == .verify)
        #expect(try parse(["--launcher", "--help"]).launcher)
        #expect(try parse(["--service"]).service)
        #expect(try parse(["-h"]).help)
        #expect(try parse(["--demo"]).tabPolicy(preference: .tabs) == .composed)
        #expect(try parse(["--smoke"]).tabPolicy(preference: .composed) == .tabs)
        #expect(try parse(["--smoke", "--workspaces"]).tabPolicy(preference: .composed) == .workspaces)
        #expect(try parse([]).tabPolicy(preference: .workspaces) == .workspaces)
        #expect(try parse(["--no-tabs"]).tabPolicy(preference: .tabs) == .composed)
    }

    @Test func invalidCommandLinesExplainTheProblem() throws {
        let failures: [[String]] = [
            ["--bogus"], ["-x"], ["--cwd"], ["-c"], ["--tabs", "--no-tabs"], ["--demo", "--smoke"],
            ["--demo", "file"], ["--smoke", "+3"], ["-"], [""], ["a\0b"],
            Array(repeating: "+1", count: 11),
        ]
        for arguments in failures {
            #expect(throws: LaunchOptions.Failure.self, "\(arguments)") { try parse(arguments) }
        }
        #expect(try parse(Array(repeating: "+1", count: 10)).editorOptions.count == 10)
    }

    @Test func forwardedArgumentsMeanTheSameAnywhere() throws {
        let original = try parse(["--workspaces", "+3", "-p", "a", "--", "-b"], in: "/home/me/proj")
        #expect(
            original.forwarded == [
                "--cwd", "/home/me/proj", "--workspaces", "+3", "-p", "--", "/home/me/proj/a", "/home/me/proj/-b",
            ])
        let replayed = try parse(original.forwarded, in: "/")
        #expect(replayed == original)
    }
}

struct PreferencesTests {
    @Test func defaultsRoundTripAndIgnoreInvalidValues() throws {
        let suite = "picovim-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(Preferences(defaults) == Preferences())
        var custom = Preferences()
        custom.fontName = "Menlo"
        custom.fontSize = 16.5
        custom.tabs = .workspaces
        custom.commandKeys = .neovim
        custom.neovimPath = "/opt/nvim/bin/nvim"
        custom.shellEnvironment = false
        custom.openFiles = .frontWindow
        custom.quitWithLastWindow = false
        custom.nativeNotifications = false
        custom.nativeSurfaces.remove(.packages)
        custom.holdToRepeat = false
        custom.windowTabs = true
        custom.ligatures = true
        custom.smoothScroll = true
        custom.cursorParticles = .pixiedust
        custom.multigrid = true
        custom.windowAnimations = false
        custom.floatShadows = false
        custom.floatBlur = false
        custom.copyShine = false
        custom.save(to: defaults)
        #expect(Preferences(defaults) == custom)
        defaults.set(400.0, forKey: "FontSize")
        defaults.set("sideways", forKey: "TabPolicy")
        let repaired = Preferences(defaults)
        #expect(repaired.fontSize == 14 && repaired.tabs == .composed)
    }

    @Test func environmentOverridesSettings() {
        var preferences = Preferences()
        preferences.commandKeys = .neovim
        preferences.neovimPath = "/opt/nvim"
        #expect(preferences.resolvedCommandKeys([:]) == .neovim)
        #expect(preferences.resolvedCommandKeys(["PICOVIM_COMMAND_KEYS": "native"]) == .mac)
        #expect(preferences.resolvedCommandKeys(["PICOVIM_COMMAND_KEYS": "mac"]) == .mac)
        preferences.commandKeys = .mac
        #expect(preferences.resolvedCommandKeys(["PICOVIM_COMMAND_KEYS": "neovim"]) == .neovim)
        #expect(preferences.executable([:]) == URL(fileURLWithPath: "/opt/nvim"))
        #expect(preferences.executable(["PICOVIM_NVIM": "/elsewhere"]) == nil)
        preferences.neovimPath = ""
        #expect(preferences.executable([:]) == nil)
    }

    @Test func menuShortcutsReachTheMenusOnlyInMacMode() {
        let zoom: [(String, KeyModifiers)] = [
            ("=", .command), ("+", [.command, .shift]), ("-", .command), ("0", .command), ("n", [.command, .shift]),
            ("f", [.command, .control]),
        ]
        for (base, modifiers) in zoom {
            let stroke = KeyStroke(.character, text: base, base: base, modifiers: modifiers)
            #expect(stroke.route() == .system, "\(base)")
            #expect(stroke.route(nativeShortcuts: false) != .system, "\(base)")
        }
        #expect(KeyStroke(.character, text: "n", modifiers: .command).route() == .shortcut(.new))
        #expect(
            KeyStroke(.character, text: "n", modifiers: [.command, .option]).route() == .notation("<M-D-n>"))
    }
}

struct ShellEnvironmentTests {
    @Test func parseIgnoresBannersAndKeepsValuesWithEquals() {
        let marker = "MARK"
        var data = Data("Welcome!\nMARK".utf8)
        data.append(Data("PATH=/a:/b\0EMPTY=\0EQ=x=y\0MULTI=1\n2\0=bad\0MARKbye".utf8))
        let parsed = ShellEnvironment.parse(data, marker: marker)
        #expect(parsed == ["PATH": "/a:/b", "EMPTY": "", "EQ": "x=y", "MULTI": "1\n2"])
        #expect(ShellEnvironment.parse(Data("MARKPATH=/a".utf8), marker: marker) == nil)
        #expect(ShellEnvironment.parse(Data("MARKHOME=/a\0MARK".utf8), marker: marker) == nil)
    }

    @Test func mergeKeepsInheritedValuesAndDropsShellState() {
        let merged = ShellEnvironment.merge(
            ["PATH": "/usr/bin", "__CFBundleIdentifier": "app", "HOME": "/h"],
            [
                "PATH": "/opt/bin:/usr/bin", "SHLVL": "2", "PWD": "/h", "_": "/usr/bin/env", "TERM": "dumb",
                "GOPATH": "/g",
            ])
        #expect(merged == ["PATH": "/opt/bin:/usr/bin", "__CFBundleIdentifier": "app", "HOME": "/h", "GOPATH": "/g"])
        #expect(ShellEnvironment.needsCapture(["PATH": "/usr/bin"]))
        #expect(!ShellEnvironment.needsCapture(["TERM": "xterm-256color"]))
    }

    private func shell(_ body: String) throws -> (URL, URL) {
        let root = URL(fileURLWithPath: "/tmp/picovim-shell-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let script = root.appendingPathComponent("fakesh")
        try ("#!/bin/sh\n" + body).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (root, script)
    }

    @Test func captureRunsTheLoginShellAndReadsItsEnvironment() async throws {
        // A stand-in login shell: check the flags, print a banner, export a
        // profile variable and run the requested command.
        let (root, script) = try shell(
            """
            [ "$1 $2 $3" = "-l -i -c" ] || exit 9
            echo "motd banner"
            export PROFILE_ONLY=loaded PATH="/profile/bin:$PATH"
            eval "$4"
            echo trailing
            """)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = ["PATH": "/usr/bin:/bin", "HOME": root.path, "TERM": "should-not-pass"]
        let captured = try #require(await ShellEnvironment.capture(shell: script.path, base: base, timeout: 5))
        #expect(captured["PROFILE_ONLY"] == "loaded")
        #expect(captured["PATH"] == "/profile/bin:/usr/bin:/bin")
        #expect(captured["TERM"] == nil)
    }

    @Test func aNonInteractiveCaptureSkipsDashI() async throws {
        let (root, script) = try shell(
            """
            [ "$1 $2" = "-l -c" ] || exit 9
            export LOGIN_ONLY=yes
            eval "$3"
            """)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = ["PATH": "/usr/bin:/bin", "HOME": root.path]
        let captured = await ShellEnvironment.capture(shell: script.path, base: base, interactive: false, timeout: 30)
        #expect(captured?["LOGIN_ONLY"] == "yes")
        #expect(await ShellEnvironment.capture(shell: script.path, base: base, timeout: 30) == nil)
    }

    @Test func captureGivesUpOnAHungShell() async throws {
        let (root, script) = try shell("sleep 30\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let captured = await ShellEnvironment.capture(
            shell: script.path, base: ["PATH": "/usr/bin:/bin", "HOME": root.path], timeout: 0.5)
        #expect(captured == nil)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(await ShellEnvironment.capture(shell: "/nonexistent/sh", base: [:], timeout: 1) == nil)
    }

    @Test func onlyKnownVariablesAreRememberedAndOthersMeanWaiting() {
        let base = ["PATH": "/usr/bin", "HOME": "/h"]
        let plain = [
            "PATH": "/opt/bin:/usr/bin", "HOME": "/h", "EDITOR": "nvim", "LC_ALL": "C", "SHLVL": "1", "TERM": "dumb",
            "FNM_DIR": "/f", "STARSHIP_SESSION_KEY": "1",
        ]
        let remembered = RememberedEnvironment(inherited: base, captured: plain)
        #expect(remembered?.variables == ["PATH": "/opt/bin:/usr/bin", "EDITOR": "nvim", "LC_ALL": "C"])
        // macOS starts apps with XPC_FLAGS=1 and their children with 0x0.
        var app = base
        app["XPC_FLAGS"] = "1"
        var shell = plain
        shell["XPC_FLAGS"] = "0x0"
        #expect(RememberedEnvironment(inherited: app, captured: shell) == remembered)
        // A variable that may be a secret is never kept: the launch waits.
        var secret = plain
        secret["SOME_API_KEY"] = "hidden"
        #expect(RememberedEnvironment(inherited: base, captured: secret) == nil)
    }

    @Test func aRunningNeovimTakesLateVariablesWithoutLosingItsOwn() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        var started = profile.environment
        started["PATH"] = "/old/bin:/usr/bin:/bin"
        started["EDITOR"] = "ed"
        var fresh = started
        fresh["PATH"] = "/new/bin:/usr/bin:/bin"
        fresh["EDITOR"] = "nvim"
        fresh["ADDED"] = "yes"
        fresh["TAKEN"] = "shell"
        let changes = RememberedEnvironment.changes(started: started, fresh: fresh)
        #expect(changes.map(\.name) == ["ADDED", "EDITOR", "PATH", "TAKEN"])
        let editor = try await NeovimSession.launch(
            executable: profile.executable, arguments: [], environment: started, directory: profile.root)
        do {
            // As mason.nvim and a user's init.lua do.
            _ = try await editor.lua(
                "vim.env.PATH = '/mason/bin:' .. vim.env.PATH vim.env.TAKEN = 'config' return 1")
            try await editor.adopt(changes)
            let value = try await editor.lua(
                "return {vim.env.PATH, vim.env.EDITOR, vim.env.ADDED, vim.env.TAKEN}")
            #expect(
                try value.elements().map { try $0.text } == [
                    "/mason/bin:/new/bin:/usr/bin:/bin", "nvim", "yes", "config",
                ])
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func aPreparedNeovimLoadsNothingUntilItIsAttached() async throws {
        let profile = try Profile(config: "vim.fn.writefile({'loaded'}, vim.env.PICOVIM_MARK)")
        defer { withExtendedLifetime(profile) {} }
        let mark = profile.root.appendingPathComponent("mark")
        var environment = profile.environment
        environment["PICOVIM_MARK"] = mark.path
        func prepare() async throws -> NeovimSession.Prepared {
            try await NeovimSession.prepare(
                executable: profile.executable, arguments: [], environment: environment, directory: profile.root)
        }
        let unused = try await prepare()
        let used = try await prepare()
        try await Task.sleep(for: .milliseconds(200))
        await unused.discard()
        #expect(!FileManager.default.fileExists(atPath: mark.path))
        await #expect(throws: (any Error).self) { try await unused.attach(width: 80, height: 24) }

        let editor = try await used.attach(width: 70, height: 20)
        do {
            let size = try await editor.lua("return {vim.o.columns, vim.o.lines}")
            #expect(size == .array([.int(70), .int(20)]))
            #expect(FileManager.default.fileExists(atPath: mark.path))
            try await editor.discardFixture()
        } catch {
            try? await editor.discardFixture()
            throw error
        }
    }

    @Test func loginShellFallsBackFromInvalidValues() {
        #expect(ShellEnvironment.loginShell(["SHELL": "/bin/sh"]) == "/bin/sh")
        #expect(ShellEnvironment.loginShell(["SHELL": "zsh"]).hasPrefix("/"))
        #expect(ShellEnvironment.loginShell(["SHELL": "/nonexistent"]).hasPrefix("/"))
    }
}

@Suite(.serialized)
struct LaunchArgumentTests {
    @Test func neovimOpensFilesAtTheRequestedLineInTheWorkingDirectory() async throws {
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        let folder = profile.root.appendingPathComponent("my project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("-first.txt")
        let second = folder.appendingPathComponent("second.txt")
        try "a\nb\nc\nd\n".write(to: first, atomically: true, encoding: .utf8)
        try "x\n".write(to: second, atomically: true, encoding: .utf8)
        let options = try LaunchOptions.parse(
            ["+3", "-O", "--", "-first.txt", "second.txt"], workingDirectory: folder.path)
        let editor = try await NeovimSession.launch(
            executable: profile.executable, arguments: options.neovimArguments, environment: profile.environment,
            directory: URL(fileURLWithPath: try #require(options.directory)))
        do {
            let state = try await withTimeout(.seconds(5), "files loaded") {
                while true {
                    let value = try await editor.lua(
                        "return {vim.fn.line('.'), vim.fn.getcwd(), vim.fn.expand('%:t'), #vim.api.nvim_tabpage_list_wins(0)}"
                    )
                    let parts = try value.elements()
                    if try parts[2].text == "-first.txt" { return parts }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            #expect(try state[0].number == 3)
            // /tmp is a symbolic link on macOS. Neovim reports the resolved folder.
            #expect(
                try URL(fileURLWithPath: state[1].text).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
            #expect(try state[3].number == 2)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.discardFixture()
    }

    @Test func argumentsThatReplaceTheEmbeddedUIAreRefused() async throws {
        for argument in ["--headless", "--embed", "--listen", "-es", "--remote-send", "-l", "--version"] {
            #expect(throws: NeovimError.self, "\(argument)") { try NeovimSession.validateArguments([argument]) }
        }
        try NeovimSession.validateArguments(["+1", "-O", "-c", "set nu", "--", "--headless", "-l"])
        #expect(throws: NeovimError.self) { try NeovimSession.validateArguments(["--", "a\0b"]) }
        let profile = try Profile()
        defer { withExtendedLifetime(profile) {} }
        await #expect(throws: NeovimError.self) {
            _ = try await NeovimSession.launch(
                executable: profile.executable, arguments: ["--headless"], environment: profile.environment)
        }
    }

    @Test func discoverySearchesVersionManagersAfterPath() {
        let directories = NeovimSession.searchPath(["PATH": "/first:/usr/bin:relative:/first", "HOME": "/Users/me"])
        #expect(directories.first == "/first")
        #expect(directories.filter { $0 == "/first" }.count == 1)
        #expect(!directories.contains("relative"))
        #expect(directories.contains("/Users/me/.local/bin"))
        #expect(directories.contains("/Users/me/.local/share/bob/nvim-bin"))
        #if os(macOS)
            #expect(directories.contains("/opt/homebrew/bin"))
        #endif
    }
}

struct ProfileTests {
    @Test func profilesAreRelativeFolderNames() throws {
        let options = try LaunchOptions.parse(["--profile", "nvim-minimal", "a"], workingDirectory: "/w") { _ in false }
        #expect(options.profile == "nvim-minimal")
        #expect(options.forwarded.starts(with: ["--cwd", "/w", "--profile", "nvim-minimal"]))
        #expect(options.sessionFolder == nil)
        for bad in ["", "/abs", "../up", "a/../b", "a//b"] {
            #expect(throws: LaunchOptions.Failure.self) {
                try LaunchOptions.parse(["--profile", bad], workingDirectory: "/w") { _ in false }
            }
        }
        #expect(LaunchOptions.validProfile("lazyvim/test"))
    }

    @Test func listsConfigFoldersBesideNvim() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString)")
        for (name, file) in [("nvim", "init.lua"), ("lazyvim", "init.lua"), ("Minimal", "init.vim"), ("git", "config")]
        {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(file))
        }
        #expect(configProfiles(environment: ["XDG_CONFIG_HOME": root.path]) == ["lazyvim", "Minimal"])
        #expect(configProfiles(environment: [:], home: root.path + "/missing").isEmpty)
    }

    @Test func neovimLoadsTheProfilesConfiguration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("appname-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("picotest")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "vim.g.profile_loaded = vim.env.NVIM_APPNAME".write(
            to: folder.appendingPathComponent("init.lua"), atomically: true, encoding: .utf8)
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_CONFIG_HOME"] = root.path
        environment["NVIM_APPNAME"] = "picotest"
        let editor = try await NeovimSession.launch(
            executable: nil, arguments: [], environment: environment, directory: root, width: 80, height: 24)
        let loaded = try await editor.lua("return vim.g.profile_loaded")
        let config = try await editor.lua("return vim.fn.stdpath('config')")
        try await editor.shutdown()
        #expect(loaded == .string("picotest"))
        #expect(config == .string(folder.path))
    }
}
