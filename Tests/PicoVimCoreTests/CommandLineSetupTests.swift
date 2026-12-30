import Foundation
import Testing

@testable import PicoVimCore

struct CommandLineSetupTests {
    /// A pretend app, home folder and Git configuration, all disposable.
    private func withSetup(_ body: (CommandLineSetup, URL, _ git: ([String]) async -> String) async throws -> Void)
        async throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("picovim it's \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let launcher = root.appendingPathComponent("PicoVim.app/Contents/Resources/bin/picovim")
        try FileManager.default.createDirectory(
            at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = "#!/bin/sh\necho \"$@\" > \"$(dirname \"$0\")/ran\"\n"
        try script.write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
        let environment = ["GIT_CONFIG_GLOBAL": root.appendingPathComponent("gitconfig").path]
        try "".write(to: root.appendingPathComponent("gitconfig"), atomically: true, encoding: .utf8)
        let setup = CommandLineSetup(
            launcher: launcher, folder: root.appendingPathComponent("home/bin"), environment: environment)
        try await body(setup, root) { arguments in
            let result = await Git.run(["config", "--global"] + arguments, in: root, environment: environment)
            return String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
    }

    @Test func theCommandIsLinkedAndUnlinked() async throws {
        try await withSetup { setup, root, _ in
            let files = FileManager.default
            #expect(await setup.state() == .init())
            // Only an app bundle has the launcher.
            let app: Bundle = try #require(Bundle(url: root.appendingPathComponent("PicoVim.app")))
            #expect(CommandLineSetup(bundle: app)?.launcher.lastPathComponent == "picovim")
            #expect(CommandLineSetup(bundle: try #require(Bundle(url: root))) == nil)
            try await setup.setLinked(true)
            #expect(await setup.state() == .init(linked: true))
            #expect(try files.destinationOfSymbolicLink(atPath: setup.link.path) == setup.launcher.path)
            try await setup.setLinked(false)
            #expect(await setup.state() == .init() && files.fileExists(atPath: setup.launcher.path))
            try await setup.setLinked(false)

            // A link left by a copy that has gone is replaced, but not removed as if it were this one's.
            let old = root.appendingPathComponent("Old/PicoVim.app/Contents/Resources/bin/picovim").path
            try files.createSymbolicLink(atPath: setup.link.path, withDestinationPath: old)
            #expect(await setup.state().linked == false)
            try await setup.setLinked(false)
            #expect(try files.destinationOfSymbolicLink(atPath: setup.link.path) == old)
            try await setup.setLinked(true)
            #expect(await setup.state().linked)
        }
    }

    @Test func somebodyElsesCommandIsLeftAlone() async throws {
        try await withSetup { setup, _, _ in
            let files = FileManager.default
            try files.createDirectory(at: setup.link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "mine".write(to: setup.link, atomically: true, encoding: .utf8)
            for on in [true, false] {
                await #expect(throws: CommandLineSetup.Failure.self) { try await setup.setLinked(on) }
            }
            #expect(try String(contentsOf: setup.link, encoding: .utf8) == "mine")
            try files.removeItem(at: setup.link)
            try files.createSymbolicLink(atPath: setup.link.path, withDestinationPath: "/usr/bin/true")
            for on in [true, false] {
                await #expect(throws: CommandLineSetup.Failure.self) { try await setup.setLinked(on) }
            }
            #expect(try files.destinationOfSymbolicLink(atPath: setup.link.path) == "/usr/bin/true")
        }
    }

    @Test func gitsEditorComesBackWhenSwitchedOff() async throws {
        try await withSetup { setup, _, git in
            try await setup.setEditsGit(true)
            #expect(await setup.state() == .init(editsGit: true))
            try await setup.setEditsGit(false)
            #expect(await git(["--list"]).isEmpty)

            _ = await git(["core.editor", "code --wait"])
            #expect(await setup.state().editsGit == false)
            try await setup.setEditsGit(false)
            #expect(await git(["core.editor"]) == "code --wait")
            try await setup.setEditsGit(true)
            try await setup.setEditsGit(true)
            #expect(await setup.state().editsGit)
            try await setup.setEditsGit(false)
            #expect(await git(["--list"]) == "core.editor=code --wait")
        }
    }

    @Test func gitRunsTheLauncherAndSurvivesUnlinking() async throws {
        try await withSetup { setup, root, git in
            try await setup.setLinked(true)
            // Set by hand, as the README shows, this finds PicoVim through the link.
            _ = await git(["core.editor", "picovim --wait"])
            #expect(await setup.state() == .init(linked: true, editsGit: true))
            try await setup.setLinked(false)
            #expect(await setup.state() == .init(editsGit: true))

            // Git itself runs the command, from a path with a space and a quote.
            let process = Process()
            let program: URL = try #require(Executable.find("git"))
            process.executableURL = program
            process.arguments = ["config", "--global", "--edit"]
            process.currentDirectoryURL = root
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_EDITOR"] = nil
            environment["TERM"] = "xterm"
            environment["GIT_CONFIG_GLOBAL"] = root.appendingPathComponent("gitconfig").path
            process.environment = environment
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            let ran = setup.launcher.deletingLastPathComponent().appendingPathComponent("ran")
            #expect(try String(contentsOf: ran, encoding: .utf8).hasPrefix("--wait /"))
        }
    }
}
