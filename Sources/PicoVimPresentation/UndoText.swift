import Foundation
import PicoVimCore

/// How the undo history panel words each state.
package enum UndoText {
    package static func title(_ state: UndoHistory.State) -> String {
        state.sequence == 0 ? "Original" : "Change \(state.sequence)"
    }

    /// Age, whether it was written, and whether it is on an abandoned branch.
    package static func detail(_ state: UndoHistory.State, current: Int, now: Date = Date()) -> String {
        var parts: [String] = []
        if state.sequence == current { parts.append("Now") }
        if let time = state.time { parts.append(BlameText.age(time, now: now)) }
        if let save = state.save { parts.append(save == 1 ? "Saved" : "Saved (\(save))") }
        if !state.onPath { parts.append("Undone branch") }
        return parts.joined(separator: " · ")
    }
}
