import Foundation
import PicoVimCore

/// What one window shows of Neovim's notifications and progress: toasts,
/// running tasks and a history. Time is passed in, so tests need no clock.
package struct NoticeCenter: Equatable, Sendable {
    package typealias Level = EditorNotice.Notification.Level

    package struct Entry: Equatable, Sendable, Identifiable {
        package let id: Int
        package let message: String
        package let level: Level
        package let title: String
        package let date: Date
        /// How many identical notifications arrived in a row.
        package var count: Int
        /// Toasts disappear at this time unless dismissed sooner.
        package var expires: Date
    }

    package struct Task: Equatable, Sendable, Identifiable {
        package var progress: EditorNotice.Progress
        package let started: Date
        /// Set when the task finishes; it lingers briefly so the end is seen.
        package var removeAt: Date?

        package var id: String { progress.id }
        /// "lua_ls: Indexing · 3/40 files", without empty parts.
        package var label: String {
            let head = [progress.source, progress.title].filter { !$0.isEmpty }.joined(separator: ": ")
            return [head, progress.message].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// Newest first, at most `historyLimit`.
    package private(set) var history: [Entry] = []
    /// Ids of history entries shown as toasts, newest first.
    package private(set) var toasts: [Int] = []
    /// Running and just-finished tasks, oldest first.
    package private(set) var tasks: [Task] = []
    /// Notifications since the history was last opened.
    package private(set) var unread = 0
    /// Neovim's latest short message, as one toast that changes in place, so
    /// a run of search counts or yanks never stacks. It has its own history
    /// in `:messages` and stays out of this one.
    package private(set) var message: Entry?
    private var nextID = 1

    /// The `id` of the toast for Neovim's own messages.
    package static let messageID = 0

    package static let historyLimit = 200
    package static let visibleToasts = 3

    package init() {}

    /// Debug and trace go to the history only.
    package static func showsToast(_ level: Level) -> Bool { level >= .info }

    package static func duration(_ level: Level, message: String) -> TimeInterval {
        let base: TimeInterval =
            switch level {
            case .error: 10
            case .warn: 7
            default: 4
            }
        // Longer messages stay longer, up to twice as long.
        return base * min(2, 1 + Double(message.count) / 400)
    }

    package var toastEntries: [Entry] {
        [message].compactMap { $0 } + toasts.compactMap { id in history.first { $0.id == id } }
    }

    /// Shows what Neovim has just written, replacing its previous message.
    package mutating func show(_ messages: [ExternalMessage], at now: Date) {
        let text = messages.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let level: Level =
            messages.contains(where: \.isError) ? .error : messages.contains(where: \.isWarning) ? .warn : .info
        message = Entry(
            id: Self.messageID, message: text, level: level, title: level == .info ? "Neovim" : "", date: now, count: 1,
            expires: now.addingTimeInterval(Self.duration(level, message: text)))
    }

    package var running: [Task] { tasks.filter { !$0.progress.finished } }

    /// The overall fraction when every running task reports one, else nil.
    package var overallPercent: Int? {
        let values = running.compactMap(\.progress.percent)
        guard !values.isEmpty, values.count == running.count else { return nil }
        return values.reduce(0, +) / values.count
    }

    package mutating func receive(_ notice: EditorNotice, at now: Date) {
        switch notice {
        case .notification(let note): notify(note, at: now)
        case .progress(let progress): update(progress, at: now)
        case .problems, .debug, .select, .input, .outline, .scroll, .markdown, .line, .picker, .messagesTaken, .yank,
            .folds, .folders, .completion, .zen, .open,
            .scope, .indent, .colors, .statusBars, .callouts, .minimap, .terminals,
            .lightbulb,
            .keyHints:
            break
        }
    }

    private mutating func notify(_ note: EditorNotice.Notification, at now: Date) {
        let toast = Self.showsToast(note.level)
        let expires = now.addingTimeInterval(Self.duration(note.level, message: note.message))
        // A repeat of the newest notification counts up instead of stacking.
        if var last = history.first, last.message == note.message, last.level == note.level,
            last.title == note.title, now.timeIntervalSince(last.date) < 10
        {
            last.count += 1
            last.expires = expires
            history[0] = last
            if toast && !toasts.contains(last.id) { toasts.insert(last.id, at: 0) }
        } else {
            let entry = Entry(
                id: nextID, message: note.message, level: note.level, title: note.title, date: now, count: 1,
                expires: expires)
            nextID += 1
            history.insert(entry, at: 0)
            if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
            if toast { toasts.insert(entry.id, at: 0) }
        }
        if toast { unread += 1 }
        if toasts.count > Self.visibleToasts { toasts.removeLast(toasts.count - Self.visibleToasts) }
        toasts.removeAll { id in !history.contains { $0.id == id } }
    }

    private mutating func update(_ progress: EditorNotice.Progress, at now: Date) {
        let removeAt: Date? =
            switch progress.status {
            case .running: nil
            case .success: now.addingTimeInterval(1.5)
            case .failed, .cancel: now.addingTimeInterval(5)
            }
        if let index = tasks.firstIndex(where: { $0.id == progress.id }) {
            tasks[index].progress = progress
            tasks[index].removeAt = removeAt
        } else if progress.status == .running {
            tasks.append(Task(progress: progress, started: now, removeAt: nil))
        } else if progress.status != .success {
            // A failure seen without its start still deserves a moment on screen.
            tasks.append(Task(progress: progress, started: now, removeAt: removeAt))
        }
        // A task that never reports its end must not stay forever.
        tasks.removeAll { $0.removeAt == nil && now.timeIntervalSince($0.started) > 600 }
    }

    package mutating func dismiss(_ id: Int) {
        if id == Self.messageID { message = nil }
        toasts.removeAll { $0 == id }
    }

    package mutating func dismissAll() {
        message = nil
        toasts.removeAll()
    }

    /// Opening the history marks everything read and clears the toasts.
    package mutating func markRead() {
        unread = 0
        toasts.removeAll()
    }

    package mutating func clearHistory() {
        history.removeAll()
        toasts.removeAll()
        unread = 0
    }

    /// Drops expired toasts and finished tasks. Pausing keeps toasts, for a
    /// pointer resting on them.
    package mutating func tick(at now: Date, pauseToasts: Bool = false) {
        if !pauseToasts {
            toasts.removeAll { id in history.first { $0.id == id }.map { $0.expires <= now } ?? true }
            if let message, message.expires <= now { self.message = nil }
        }
        tasks.removeAll { $0.removeAt.map { $0 <= now } ?? false }
    }

    /// When `tick` next changes something, or nil when nothing is pending.
    package func nextDeadline(pauseToasts: Bool = false) -> Date? {
        let toastTimes = pauseToasts ? [] : toastEntries.map(\.expires)
        return (toastTimes + tasks.compactMap(\.removeAt)).min()
    }
}
