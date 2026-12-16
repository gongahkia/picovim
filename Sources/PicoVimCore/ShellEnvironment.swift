import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// A Finder or Dock launch inherits launchd's minimal environment, not the
/// user's shell profile. Language servers, formatters and version managers
/// then go missing in Neovim. Ask the user's login shell once instead.
public enum ShellEnvironment {
    /// Terminals export TERM. Finder, the Dock and launchd do not.
    public static func needsCapture(_ environment: [String: String]) -> Bool {
        environment["TERM"] == nil
    }

    /// Variables that describe the capturing shell or a terminal, not the user.
    static let transient: Set<String> = [
        "_", "SHLVL", "PWD", "OLDPWD", "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID",
        "TMUX", "TMUX_PANE", "COLUMNS", "LINES", "PS1", "ZSH_EXECUTION_STRING",
    ]

    /// Captured values override the inherited ones. Inherited variables the
    /// shell did not report stay, such as launchd's `__CFBundleIdentifier`.
    public static func merge(_ inherited: [String: String], _ captured: [String: String]) -> [String: String] {
        var result = inherited
        for (name, value) in captured where !transient.contains(name) { result[name] = value }
        return result
    }

    /// Extract NUL-separated `NAME=value` pairs between two markers. Shell
    /// startup files may print banners before and after the payload.
    static func parse(_ output: Data, marker: String) -> [String: String]? {
        let token = Data(marker.utf8)
        guard let first = output.range(of: token),
            let second = output.range(of: token, in: first.upperBound..<output.endIndex)
        else { return nil }
        var result: [String: String] = [:]
        for entry in output[first.upperBound..<second.lowerBound].split(separator: 0) {
            guard let text = String(data: Data(entry), encoding: .utf8), let equals = text.firstIndex(of: "="),
                equals != text.startIndex
            else { continue }
            result[String(text[..<equals])] = String(text[text.index(after: equals)...])
        }
        return result["PATH"] == nil ? nil : result
    }

    /// The account's login shell: SHELL if absolute, then the password
    /// database, then the platform default.
    public static func loginShell(_ environment: [String: String]) -> String {
        if let shell = environment["SHELL"], shell.hasPrefix("/"),
            FileManager.default.isExecutableFile(atPath: shell)
        {
            return shell
        }
        if let entry = getpwuid(getuid()), let pointer = entry.pointee.pw_shell {
            let shell = String(cString: pointer)
            if shell.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: shell) { return shell }
        }
        #if os(macOS)
            return "/bin/zsh"
        #else
            return "/bin/sh"
        #endif
    }

    /// Run an interactive login shell without a terminal and read its
    /// environment. Shells that load version managers can take seconds.
    /// Returns nil on timeout or unusable output. Interactive
    /// startup files may prompt, start tmux or never return, so the shell
    /// gets no input, a bounded time and is terminated if still running.
    /// `interactive` adds `-i`, so `.zshrc` and `.bashrc` run as in a
    /// terminal. Without it only login files such as `.zprofile` run, which
    /// is much faster when the interactive setup is heavy.
    public static func capture(
        shell: String, base: [String: String], interactive: Bool = true, timeout: TimeInterval = 10
    ) async -> [String: String]? {
        let marker = "PICOVIM-ENV-" + UUID().uuidString
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        let command = "printf '%s' \(marker); /usr/bin/env -0; printf '%s' \(marker)"
        process.arguments = (interactive ? ["-l", "-i", "-c"] : ["-l", "-c"]) + [command]
        var environment = base
        environment.removeValue(forKey: "TERM")
        process.environment = environment
        if let home = base["HOME"], home.hasPrefix("/") { process.currentDirectoryURL = URL(fileURLWithPath: home) }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let state = CaptureState()

        return await withCheckedContinuation { continuation in
            state.continuation = continuation
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                // A grandchild may hold the pipe open after the shell exits.
                // The closing marker, not EOF, completes the capture.
                if chunk.isEmpty {
                    state.finish(nil, process: process, handle: handle)
                } else if let result = state.append(chunk, marker: marker) {
                    state.finish(result, process: process, handle: handle)
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish(nil, process: process, handle: output.fileHandleForReading)
            }
            do {
                try process.run()
            } catch {
                state.finish(nil, process: process, handle: output.fileHandleForReading)
            }
        }
    }
}

/// Collects output from Foundation's reader thread and resumes exactly once.
private final class CaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var done = false
    var continuation: CheckedContinuation<[String: String]?, Never>?

    func append(_ chunk: Data, marker: String) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        // Bound memory if a startup file prints without end.
        if buffer.count > 4 * 1024 * 1024 { buffer.removeAll() }
        return ShellEnvironment.parse(buffer, marker: marker)
    }

    func finish(_ result: [String: String]?, process: Process, handle: FileHandle) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        let resume = continuation
        continuation = nil
        lock.unlock()
        handle.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        resume?.resume(returning: result)
    }
}
