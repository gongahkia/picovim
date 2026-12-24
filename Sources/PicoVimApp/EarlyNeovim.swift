import AppKit
import PicoVimCore
import PicoVimPresentation

/// Starts a window's Neovim before the window exists.
///
/// `main` prepares one while AppKit loads. If the first window then wants the
/// same executable, arguments, environment and folder, it takes that one;
/// otherwise nobody does and it is discarded, before reading any
/// configuration. It attaches while the window is still being built when the
/// last launch, with the same `signature`, tells the grid's size.
@MainActor
enum EarlyNeovim {
    struct Request: Equatable, Sendable {
        var executable: URL?
        var arguments: [String]
        var environment: [String: String]
        var directory: URL
    }

    private static var waiting: (request: Request, task: Task<NeovimSession.Prepared, Error>)?

    static func prepare(_ request: Request) {
        waiting = (
            request,
            Task.detached(priority: .userInitiated) {
                try await NeovimSession.prepare(
                    executable: request.executable, arguments: request.arguments, environment: request.environment,
                    directory: request.directory)
            }
        )
    }

    /// Nobody will take the prepared Neovim.
    static func discard() {
        guard let task = waiting?.task else { return }
        waiting = nil
        Task.detached { await (try? task.value)?.discard() }
    }

    /// Neovim's working directory. Finder starts apps in /, so fall back to home.
    static func directory(_ options: LaunchOptions) -> URL {
        if let directory = options.directory, LaunchOptions.directoryExists(directory) {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    nonisolated static func environment(_ base: [String: String], _ options: LaunchOptions) -> [String: String] {
        guard let profile = options.profile else { return base }
        return base.merging(["NVIM_APPNAME": profile]) { $1 }
    }

    /// Attaches the prepared Neovim, or a new one, off the main thread.
    static func launch(_ configuration: WindowConfiguration, size: GridSize) -> Task<NeovimSession, Error> {
        let early = waiting
        waiting = nil
        let directory = directory(configuration.options)
        return Task.detached(priority: .userInitiated) {
            let options = configuration.options
            if let server = options.server {
                await (try? early?.task.value)?.discard()
                return try await NeovimSession.connect(
                    address: server, width: size.columns, height: size.rows, multigrid: configuration.multigrid)
            }
            let request = Request(
                executable: configuration.executable, arguments: options.neovimArguments,
                environment: environment(await configuration.environment(), options), directory: directory)
            LaunchTrace.mark("environment ready")
            var prepared = try? await early?.task.value
            if let other = prepared, early?.request != request {
                Task.detached { await other.discard() }
                prepared = nil
            }
            // One that failed is tried again, for its error.
            if prepared == nil {
                prepared = try await NeovimSession.prepare(
                    executable: request.executable, arguments: request.arguments, environment: request.environment,
                    directory: directory)
            }
            guard let prepared else { throw NeovimError.closed }
            let editor = try await prepared.attach(
                width: size.columns, height: size.rows, multigrid: configuration.multigrid)
            LaunchTrace.mark("Neovim attached")
            return editor
        }
    }

    // MARK: - The first window's size

    private static let key = "FirstWindowGrid"

    /// Everything that decides how many cells fit the first window.
    static func signature(_ configuration: WindowConfiguration, frame: NSRect, scale: Double) -> String {
        [
            NSStringFromSize(frame.size), "\(scale)", "\(configuration.typography)", "\(configuration.tabs)",
            "\(configuration.look.statusBar)",
        ].joined(separator: "|")
    }

    static func rememberedSize(_ signature: String) -> GridSize? {
        guard let stored = UserDefaults.standard.dictionary(forKey: key), stored["for"] as? String == signature,
            let columns = stored["columns"] as? Int, let rows = stored["rows"] as? Int,
            (1...1000).contains(columns), (1...1000).contains(rows)
        else { return nil }
        return GridSize(columns: columns, rows: rows)
    }

    static func remember(_ size: GridSize, for signature: String) {
        guard !PageTiming.enabled, rememberedSize(signature) != size else { return }
        UserDefaults.standard.set(["for": signature, "columns": size.columns, "rows": size.rows], forKey: key)
    }
}
