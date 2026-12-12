import Foundation
import PicoVimCore

package struct Profile: Sendable {
    package let root: URL
    package let environment: [String: String]
    package let executable: URL?

    package func launch(timeout: TimeInterval = 5) async throws -> NeovimSession {
        try await NeovimSession.launch(
            executable: executable, environment: environment, directory: root, requestTimeout: timeout)
    }
}

package func withProfile<T>(config: String = "", _ body: (Profile) async throws -> T) async throws -> T {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("picovim-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: root) }
    let configDir = root.appendingPathComponent("config/nvim", isDirectory: true)
    try files.createDirectory(at: configDir, withIntermediateDirectories: true)
    try config.write(to: configDir.appendingPathComponent("init.lua"), atomically: true, encoding: .utf8)

    // Allowlist rather than inheriting NVIM_APPNAME, VIMINIT, NVIM or the user's XDG roots.
    let host = ProcessInfo.processInfo.environment
    let environment = [
        "PATH": host["PATH"] ?? "/usr/bin:/bin", "HOME": root.path, "TMPDIR": root.path,
        "LANG": "C.UTF-8", "XDG_RUNTIME_DIR": root.path,
        "XDG_CONFIG_HOME": root.path + "/config", "XDG_CONFIG_DIRS": root.path + "/etc",
        "XDG_DATA_HOME": root.path + "/data", "XDG_DATA_DIRS": root.path + "/share",
        "XDG_STATE_HOME": root.path + "/state", "XDG_CACHE_HOME": root.path + "/cache",
    ]
    let executable = host["PICOVIM_NVIM"].map { URL(fileURLWithPath: $0) }
    return try await body(Profile(root: root, environment: environment, executable: executable))
}

package func withEditor<T>(config: String = "", _ body: (NeovimSession) async throws -> T) async throws -> T {
    try await withProfile(config: config) { profile in
        let editor = try await profile.launch()
        do {
            let result = try await body(editor)
            try await editor.shutdown(discardChanges: true)
            return result
        } catch {
            try? await editor.shutdown(discardChanges: true)
            throw error
        }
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
