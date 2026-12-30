import Foundation

/// The `picovim` command in `~/.local/bin` and Git's global `core.editor`,
/// both read from disk each time, since a terminal can change them too.
package struct CommandLineSetup: Sendable {
    package struct State: Equatable, Sendable {
        package var linked: Bool
        package var editsGit: Bool
        package init(linked: Bool = false, editsGit: Bool = false) { (self.linked, self.editsGit) = (linked, editsGit) }
    }
    package struct Failure: Error, Equatable {
        package let message: String
    }
    private static let inBundle = "PicoVim.app/Contents/Resources/bin/picovim"
    private static let previous = "picovim.previousEditor"

    package let launcher: URL
    package let link: URL
    private let environment: [String: String]

    /// `environment` is added to Git's, for tests.
    package init(
        launcher: URL,
        folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin"),
        environment: [String: String] = [:]
    ) {
        self.launcher = launcher
        link = folder.appendingPathComponent("picovim")
        self.environment = environment
    }

    /// Nil outside an app bundle, and where macOS runs a downloaded app from a temporary copy.
    package init?(bundle: Bundle) {
        let launcher = bundle.bundleURL.appendingPathComponent("Contents/Resources/bin/picovim")
        guard FileManager.default.isExecutableFile(atPath: launcher.path),
            !launcher.path.contains("/AppTranslocation/")
        else { return nil }
        self.init(launcher: launcher)
    }

    package func state() async -> State {
        let editor = await value("core.editor") ?? ""
        return State(
            linked: target == launcher.path,
            editsGit: Self.isPicoVim(editor) && editor.split(separator: " ").contains { $0 == "--wait" || $0 == "-f" })
    }

    package func setLinked(_ on: Bool) async throws {
        let files = FileManager.default
        if let target {
            // Another copy of PicoVim, moved or removed since, gives way.
            guard target.hasSuffix("/" + Self.inBundle) || target == launcher.path else {
                throw Failure(message: "\(link.path) links to \(target), so PicoVim left it alone.")
            }
            guard on || target == launcher.path else { return }
            // Git's editor found through the link would go with it.
            if !on, let editor = await value("core.editor"), Self.isPicoVim(editor), !editor.contains(Self.inBundle) {
                try await set("core.editor", editorCommand)
            }
            try files.removeItem(at: link)
        } else if files.fileExists(atPath: link.path) {
            throw Failure(message: "\(link.path) is another file, so PicoVim left it alone.")
        }
        guard on else { return }
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: launcher.path)
    }

    /// Keeps the editor it replaces beside it in Git's configuration, and brings it back when turned off.
    package func setEditsGit(_ on: Bool) async throws {
        let editor = await value("core.editor")
        let ours = editor.map(Self.isPicoVim) ?? false
        if on {
            if let editor, !ours { try await set(Self.previous, editor) }
            try await set("core.editor", editorCommand)
        } else if ours {
            if let before = await value(Self.previous) {
                try await set("core.editor", before)
                try await set(Self.previous, nil)
            } else {
                try await set("core.editor", nil)
            }
        }
    }

    /// The launcher's full path, so it works without the link. Git runs it with a shell.
    private var editorCommand: String { "'" + launcher.path.replacingOccurrences(of: "'", with: "'\\''") + "' --wait" }

    private var target: String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) }

    private static func isPicoVim(_ editor: String) -> Bool {
        let word = editor.split(separator: " ").first.map(String.init) ?? ""
        return editor.contains("/" + inBundle) || word.split(separator: "/").last == "picovim"
    }

    private func value(_ key: String) async -> String? {
        let result = await git(["--get", key])
        let text = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .newlines)
        return result.succeeded && !text.isEmpty ? text : nil
    }

    private func set(_ key: String, _ value: String?) async throws {
        let result = await git(value.map { [key, $0] } ?? ["--unset", key])
        guard result.succeeded else {
            throw Failure(message: result.error.isEmpty ? "Git could not change \(key)." : result.error)
        }
    }

    private func git(_ arguments: [String]) async -> Git.Output {
        await Git.run(
            ["config", "--global"] + arguments, in: FileManager.default.homeDirectoryForCurrentUser,
            environment: environment)
    }
}
