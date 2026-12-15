import Foundation

/// The command-line launcher asks the running app for a window through
/// distributed notifications. Both sides belong to the same user session, and
/// a request can do no more than running `nvim` in a terminal could.
enum Remote {
    static var identifier: String { Bundle.main.bundleIdentifier ?? "picovim" }
    /// Posted by the launcher. The object is the request ID.
    static var request: Notification.Name { Notification.Name(identifier + ".open") }
    /// Posted by the app. The object is the request ID.
    static var reply: Notification.Name { Notification.Name(identifier + ".reply") }

    enum Event: String {
        /// The window exists and Neovim is starting.
        case opened
        /// No window could be created. `message` explains why.
        case failed
        /// The window closed. `status` is Neovim's exit status.
        case closed
    }

    /// A request ID must be a single, short token.
    static func isValid(_ id: String) -> Bool {
        (8...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    struct Request {
        let id: String
        let arguments: [String]
        let environment: [String: String]
        let wait: Bool

        var userInfo: [AnyHashable: Any] {
            ["arguments": arguments, "environment": environment, "wait": wait]
        }

        init(id: String, arguments: [String], environment: [String: String], wait: Bool) {
            self.id = id
            self.arguments = arguments
            self.environment = environment
            self.wait = wait
        }

        init?(_ notification: Notification) {
            guard let id = notification.object as? String, Remote.isValid(id),
                let info = notification.userInfo, let arguments = info["arguments"] as? [String],
                let environment = info["environment"] as? [String: String]
            else { return nil }
            self.init(id: id, arguments: arguments, environment: environment, wait: info["wait"] as? Bool ?? false)
        }
    }

    static func send(_ event: Event, to id: String, message: String = "", status: Int = 0) {
        DistributedNotificationCenter.default().postNotificationName(
            reply, object: id, userInfo: ["event": event.rawValue, "message": message, "status": status],
            deliverImmediately: true)
    }
}
