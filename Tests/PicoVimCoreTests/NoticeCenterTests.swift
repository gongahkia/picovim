import Foundation
import PicoVimPresentation
import Testing

@testable import PicoVimCore

struct NoticeCenterTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
    private func note(_ message: String, _ level: EditorNotice.Notification.Level = .info, title: String = "")
        -> EditorNotice
    { .notification(.init(message: message, level: level, title: title)) }

    @Test func toastsExpireByLevelAndKeepTheirHistory() {
        var center = NoticeCenter()
        center.receive(note("saved"), at: at(0))
        center.receive(note("deprecated", .warn), at: at(0))
        center.receive(note("failed", .error), at: at(0))
        center.receive(note("internal detail", .debug), at: at(0))
        #expect(center.toastEntries.map(\.message) == ["failed", "deprecated", "saved"])
        #expect(center.history.map(\.message) == ["internal detail", "failed", "deprecated", "saved"])
        #expect(center.unread == 3, "debug goes to the history only")
        center.tick(at: at(5))
        #expect(center.toastEntries.map(\.message) == ["failed", "deprecated"])
        center.tick(at: at(8))
        #expect(center.toastEntries.map(\.message) == ["failed"])
        #expect(center.nextDeadline().map { (at(10)...at(10.5)).contains($0) } == true)
        // A pointer resting on the toasts holds them.
        center.tick(at: at(11), pauseToasts: true)
        #expect(center.toastEntries.count == 1)
        center.tick(at: at(11))
        #expect(center.toastEntries.isEmpty && center.history.count == 4)
        #expect(center.nextDeadline() == nil)
    }

    @Test func repeatsCountUpAndOnlyThreeToastsShow() {
        var center = NoticeCenter()
        for _ in 0..<3 { center.receive(note("formatting failed", .error), at: at(1)) }
        #expect(center.history.count == 1 && center.history[0].count == 3)
        #expect(center.toastEntries.count == 1 && center.unread == 3)
        // The same text after ten seconds, or with another title, is a new entry.
        center.receive(note("formatting failed", .error), at: at(20))
        center.receive(note("formatting failed", .error, title: "conform"), at: at(20))
        #expect(center.history.map(\.count) == [1, 1, 3])
        for index in 0..<5 { center.receive(note("note \(index)"), at: at(21)) }
        #expect(center.toastEntries.map(\.message) == ["note 4", "note 3", "note 2"])
        center.markRead()
        #expect(center.unread == 0 && center.toasts.isEmpty && center.history.count == 8)
        center.dismissAll()
        center.clearHistory()
        #expect(center.history.isEmpty)
    }

    @Test func longMessagesStayLonger() {
        #expect(NoticeCenter.duration(.info, message: "short") < 4.1)
        #expect(NoticeCenter.duration(.info, message: String(repeating: "x", count: 4000)) == 8)
        #expect(NoticeCenter.duration(.error, message: "x") > NoticeCenter.duration(.warn, message: "x"))
    }

    @Test func historyIsBounded() {
        var center = NoticeCenter()
        for index in 0..<250 { center.receive(note("n\(index)", .debug), at: at(Double(index) * 11)) }
        #expect(center.history.count == NoticeCenter.historyLimit && center.history[0].message == "n249")
    }

    @Test func tasksRunFinishLingerAndAverage() {
        var center = NoticeCenter()
        center.receive(.progress(.init(id: "a", source: "lua_ls", title: "Indexing", percent: 20)), at: at(0))
        center.receive(.progress(.init(id: "b", source: "vim.pack", title: "Update", percent: 60)), at: at(0))
        #expect(center.running.map(\.id) == ["a", "b"] && center.overallPercent == 40)
        center.receive(
            .progress(.init(id: "a", source: "lua_ls", title: "Indexing", message: "40/40 files", percent: 100)),
            at: at(1))
        #expect(center.tasks[0].label == "lua_ls: Indexing · 40/40 files")
        center.receive(.progress(.init(id: "c", source: "health", title: "")), at: at(1))
        #expect(center.overallPercent == nil, "one task without a percentage makes the total unknown")
        center.receive(.progress(.init(id: "a", source: "lua_ls", title: "Indexing", status: .success)), at: at(2))
        #expect(center.running.map(\.id) == ["b", "c"] && center.tasks.count == 3)
        center.tick(at: at(3.6))
        #expect(center.tasks.map(\.id) == ["b", "c"])
        center.receive(.progress(.init(id: "b", source: "vim.pack", title: "Update", status: .failed)), at: at(4))
        center.tick(at: at(8))
        #expect(center.tasks.map(\.id) == ["b", "c"], "a failure lingers longer")
        center.tick(at: at(9))
        #expect(center.tasks.map(\.id) == ["c"])
        // An end without a start shows nothing; a task that never ends is dropped after ten minutes.
        center.receive(.progress(.init(id: "z", source: "x", title: "", status: .success)), at: at(10))
        #expect(center.tasks.map(\.id) == ["c"])
        center.receive(.progress(.init(id: "d", source: "x", title: "")), at: at(700))
        #expect(center.tasks.map(\.id) == ["d"])
    }

    @Test func neovimsMessagesShareOneToastThatChangesInPlace() {
        func message(_ text: String, _ kind: String = "") -> ExternalMessage {
            ExternalMessage(kind: kind, content: [StyledChunk(text)])
        }
        var center = NoticeCenter()
        center.receive(note("server ready"), at: at(0))
        for count in 1...5 { center.show([message("/total [\(count)/5]", "search_count")], at: at(0)) }
        #expect(center.toastEntries.map(\.message) == ["/total [5/5]", "server ready"])
        #expect(center.history.count == 1 && center.unread == 1, "`:messages` keeps these, not the history")
        center.show(
            [
                message("E37: No write since last change", "emsg"),
                message("E162: No write since last change for buffer \"[No Name]\"", "emsg"),
            ], at: at(1))
        let shown = center.toastEntries.first
        #expect(shown?.level == .error && shown?.message.split(separator: "\n").count == 2)
        // Errors stay longer than the notification; the timer wakes for both.
        center.tick(at: at(6))
        #expect(center.toastEntries.map(\.id) == [NoticeCenter.messageID])
        #expect(center.nextDeadline() == shown?.expires)
        center.show([message("  \n")], at: at(6))
        #expect(center.toastEntries.first == shown, "a blank message changes nothing")
        center.tick(at: at(30), pauseToasts: true)
        #expect(!center.toastEntries.isEmpty)
        center.dismiss(NoticeCenter.messageID)
        #expect(center.toastEntries.isEmpty && center.nextDeadline() == nil)
        center.show([message("written")], at: at(40))
        center.tick(at: at(50))
        #expect(center.toastEntries.isEmpty)
    }
}
