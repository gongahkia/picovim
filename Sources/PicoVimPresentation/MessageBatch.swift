import Foundation
import PicoVimCore

/// Which of Neovim's messages belong together. Neovim leaves it to the UI to
/// age them out, so its list grows with every undo or search until the next
/// command; only what one action wrote may count as long output.
package struct MessageBatch {
    private var seen = 0
    private var start = 0
    private var arrived = Date.distantPast

    /// One command may write its messages over a few screens.
    static let gap: TimeInterval = 0.15
    /// Status that replaces itself, however fast a key repeats.
    private static let transient: Set<String> = ["undo", "search_count", "search_cmd", "bufwrite", "completion"]

    package init() {}

    /// The messages of the latest action, or nil when none are new.
    /// `continuing` keeps adding to it, while its output is on show.
    package mutating func update(_ external: ExternalScreen, at now: Date, continuing: Bool = false)
        -> [ExternalMessage]?
    {
        guard external.messageRevision != seen else { return nil }
        let fresh = external.messages.filter { $0.revision > seen }
        // A shell command writes as it goes, for as long as it runs.
        let shell = fresh.contains { $0.kind.hasPrefix("shell_") && $0.kind != "shell_cmd" }
        if !continuing, !shell, now.timeIntervalSince(arrived) > Self.gap { start = seen }
        seen = external.messageRevision
        arrived = now
        let batch = external.messages.filter { $0.revision > start }
        return batch.enumerated().filter { index, message in
            !Self.transient.contains(message.kind) || !batch[(index + 1)...].contains { $0.kind == message.kind }
        }.map(\.element)
    }

    /// Passes over everything so far, while Neovim draws its own messages.
    package mutating func skip(_ external: ExternalScreen) {
        seen = external.messageRevision
        start = seen
    }
}
