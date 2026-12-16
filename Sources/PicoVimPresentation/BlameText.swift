import Foundation
import PicoVimCore

/// The words shown for a line's blame.
package enum BlameText {
    /// "You · 3 days ago · Fix the parser", or "Not committed yet".
    package static func summary(_ line: BlameLine, you email: String?, now: Date = Date()) -> String {
        if line.uncommitted { return "Not committed yet" }
        return [author(line, you: email), age(line.time, now: now), line.summary]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Commit, author and full date, for the tooltip.
    package static func detail(_ line: BlameLine, now: Date = Date()) -> String {
        if line.uncommitted { return "This line has changes that are not committed yet." }
        let date = DateFormatter.localizedString(from: line.time, dateStyle: .medium, timeStyle: .short)
        let email = line.email.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        return "\(line.summary)\n\(line.author) <\(email)>, \(date)\n\(line.commit.prefix(10)) · Click for the commit"
    }

    static func author(_ line: BlameLine, you email: String?) -> String {
        let mail = line.email.trimmingCharacters(in: CharacterSet(charactersIn: "<>")).lowercased()
        if let email, !mail.isEmpty, mail == email.lowercased() { return "You" }
        return line.author
    }

    static func age(_ time: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(time)
        if seconds < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: time, relativeTo: now)
    }
}
