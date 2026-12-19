import Foundation
import PicoVimCore

package final class Profile: Sendable {
    package let root: URL
    package let environment: [String: String]
    package let executable: URL?

    package init(config: String = "") throws {
        let files = FileManager.default
        #if os(macOS)
            // The default per-user temporary path can exhaust Darwin's short
            // Unix socket path limit when Neovim adds its server directory.
            let temporary = URL(fileURLWithPath: "/tmp", isDirectory: true)
            let locale = "en_US.UTF-8"
        #else
            let temporary = files.temporaryDirectory
            let locale = "C.UTF-8"
        #endif
        let root = temporary.appendingPathComponent("picovim-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var ready = false
        defer { if !ready { try? files.removeItem(at: root) } }
        let configDir = root.appendingPathComponent("config/nvim", isDirectory: true)
        try files.createDirectory(at: configDir, withIntermediateDirectories: true)
        try config.write(to: configDir.appendingPathComponent("init.lua"), atomically: true, encoding: .utf8)

        // Allowlist rather than inheriting NVIM_APPNAME, VIMINIT, NVIM or the user's XDG roots.
        let host = ProcessInfo.processInfo.environment
        let environment = [
            "PATH": host["PATH"] ?? "/usr/bin:/bin", "HOME": root.path, "TMPDIR": root.path,
            "LANG": locale, "XDG_RUNTIME_DIR": root.path,
            "XDG_CONFIG_HOME": root.path + "/config", "XDG_CONFIG_DIRS": root.path + "/etc",
            "XDG_DATA_HOME": root.path + "/data", "XDG_DATA_DIRS": root.path + "/share",
            "XDG_STATE_HOME": root.path + "/state", "XDG_CACHE_HOME": root.path + "/cache",
        ]
        self.root = root
        self.environment = environment
        self.executable = try host["PICOVIM_NVIM"].map { path in
            guard path.hasPrefix("/") else { throw NeovimError.executableNotFound(path) }
            return URL(fileURLWithPath: path)
        }
        ready = true
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    package static func demo() throws -> Profile {
        try fixture("Demo")
    }

    package static func smoke() throws -> Profile {
        try fixture("Smoke")
    }

    private static func fixture(_ name: String) throws -> Profile {
        // An app bundle keeps SwiftPM's resource bundle in Contents/Resources,
        // where code signing allows it. Bundle.module only checks the bundle
        // root and the build directory, and stops the process if both are missing.
        let packaged = Bundle.main.resourceURL.flatMap {
            Bundle(url: $0.appendingPathComponent("PicoVim_IsolatedNeovim.bundle"))
        }
        guard let url = (packaged ?? Bundle.module).url(forResource: name, withExtension: "lua") else {
            throw NeovimError.transport("\(name).lua is missing from the SwiftPM resource bundle")
        }
        return try Profile(config: String(contentsOf: url, encoding: .utf8))
    }

    package func launch(
        width: Int = 80, height: Int = 24, timeout: TimeInterval = 5,
        multigrid: Bool = testMultigrid
    ) async throws -> NeovimSession {
        try await NeovimSession.launch(
            executable: executable, environment: environment, directory: root, width: width, height: height,
            requestTimeout: timeout, multigrid: multigrid)
    }
}

/// Wait for the editor's status line and cursor, including after a scene loops.
package func demoFrame(_ step: Int, in editor: NeovimSession) async throws -> Frame {
    let marker = String(format: " %02d ", step)
    let row = step == 1 ? 1 : (step <= 4 ? 6 : 0)
    return try await nextMatch(in: editor.frames, "demo step \(step)") { frame in
        frame.cursor?.row == row && frame.cursor?.column == 6 && !frame.cursorHidden
            && frame.rows.dropLast().last?.prefix(4).map(\.text).joined() == marker
    }
}

/// `PICOVIM_TEST_MULTIGRID=1` runs every test editor with ext_multigrid,
/// to check the whole suite against PicoVim's own composition.
package let testMultigrid = ProcessInfo.processInfo.environment["PICOVIM_TEST_MULTIGRID"] == "1"

package func withProfile<T>(config: String = "", _ body: (Profile) async throws -> T) async throws -> T {
    let profile = try Profile(config: config)
    defer { withExtendedLifetime(profile) {} }
    return try await body(profile)
}

package func withEditor<T>(config: String = "", _ body: (NeovimSession) async throws -> T) async throws -> T {
    try await withProfile(config: config) { profile in
        let editor = try await profile.launch()
        let result: T
        do {
            result = try await body(editor)
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.discardFixture()
        return result
    }
}

package func nextMatch<T: Sendable>(
    in stream: AsyncThrowingStream<T, Error>, _ description: String,
    matching: @Sendable @escaping (T) -> Bool = { _ in true }
) async throws -> T {
    try await withTimeout(.seconds(5), description) {
        for try await item in stream where matching(item) { return item }
        throw NeovimError.closed
    }
}

package func withTimeout<T: Sendable>(
    _ duration: Duration, _ description: String, operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: duration)
            throw NeovimError.timeout(description)
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw NeovimError.closed }
        return result
    }
}
