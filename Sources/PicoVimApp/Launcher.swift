import AppKit
import PicoVimPresentation

/// `picovim file …` from a terminal. Starts the app if needed, asks it for a
/// window with the terminal's working directory and environment, then exits,
/// or with --wait stays until that window closes and returns Neovim's status.
@MainActor
final class Launcher {
    private let options: LaunchOptions
    private let id = UUID().uuidString
    private var app: NSRunningApplication?
    private var opened = false
    private var result: Int32?
    private var observer: NSObjectProtocol?

    init(_ options: LaunchOptions) {
        self.options = options
    }

    static func main(_ options: LaunchOptions) -> Never {
        if options.help {
            print(LaunchOptions.usage)
            exit(0)
        }
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            fail("The picovim command runs from PicoVim.app. Build it with Scripts/bundle-macos.")
        }
        guard options.mode == .normal else { fail("--demo and --smoke run without the launcher.") }
        let launcher = Launcher(options)
        let status = launcher.run()
        withExtendedLifetime(launcher) {}
        exit(status)
    }

    private static func fail(_ message: String, status: Int32 = 2) -> Never {
        FileHandle.standardError.write(Data("picovim: \(message)\n".utf8))
        exit(status)
    }

    private func run() -> Int32 {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Remote.reply, object: id, queue: .main
        ) { [weak self] note in
            let event = (note.userInfo?["event"] as? String).flatMap(Remote.Event.init)
            let message = note.userInfo?["message"] as? String ?? ""
            let status = note.userInfo?["status"] as? Int ?? 0
            MainActor.assumeIsolated { self?.received(event, message: message, status: status) }
        }
        app = runningInstance() ?? start()
        let request = Remote.Request(
            id: id, arguments: options.forwarded, environment: ProcessInfo.processInfo.environment,
            wait: options.wait)
        // The app may still be registering its observer. Repeat until it
        // answers. It ignores a request ID it has already handled.
        let deadline = Date().addingTimeInterval(20)
        var nextPost = Date.distantPast
        while result == nil {
            let now = Date()
            if !opened {
                guard now < deadline else { Self.fail("PicoVim did not answer. Is it still starting?", status: 1) }
                if now >= nextPost {
                    DistributedNotificationCenter.default().postNotificationName(
                        Remote.request, object: id, userInfo: request.userInfo, deliverImmediately: true)
                    nextPost = now.addingTimeInterval(0.5)
                }
            }
            if let app, app.isTerminated {
                Self.fail(opened ? "PicoVim quit before the window closed." : "PicoVim quit unexpectedly.", status: 1)
            }
            RunLoop.main.run(mode: .default, before: now.addingTimeInterval(0.1))
        }
        return result ?? 1
    }

    private func received(_ event: Remote.Event?, message: String, status: Int) {
        switch event {
        case .opened?:
            opened = true
            if !options.wait { result = 0 }
        case .failed?:
            Self.fail(message.isEmpty ? "PicoVim could not open a window." : message, status: 1)
        case .closed?:
            result = Int32(clamping: status)
        case nil: break
        }
    }

    private func runningInstance() -> NSRunningApplication? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            $0.processIdentifier != me && !$0.isTerminated
        }
    }

    /// The terminal's environment reaches Neovim through the request, so the
    /// app itself can start like any other Mac app.
    private func start() -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--service"]
        configuration.activates = true
        // No other instance is running. This launcher's own process lives in
        // the same bundle and must not be mistaken for one.
        configuration.createsNewApplicationInstance = true
        // Launch Services calls back on its own queue. A closure formed in
        // this main-actor method would trap there, so hand over through a lock.
        let outcome = LaunchOutcome()
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) {
            @Sendable app, error in
            outcome.set(app, error)
        }
        let deadline = Date().addingTimeInterval(20)
        while outcome.pending && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        let (launched, failure) = outcome.value
        if let failure { Self.fail("Could not start PicoVim: \(failure.localizedDescription)", status: 1) }
        return launched ?? runningInstance()
    }
}

private final class LaunchOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var app: NSRunningApplication?
    private var error: Error?
    private var done = false

    func set(_ app: NSRunningApplication?, _ error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        (self.app, self.error, done) = (app, error, true)
    }

    var pending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !done
    }

    var value: (NSRunningApplication?, Error?) {
        lock.lock()
        defer { lock.unlock() }
        return (app, error)
    }
}
