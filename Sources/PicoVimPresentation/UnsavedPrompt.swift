import Foundation
import PicoVimCore

/// The question asked when Neovim refuses to close over unsaved work.
package struct UnsavedPrompt: Equatable {
    package let title: String
    package let details: String
    /// nil when there is nothing to save, only something running.
    package let save: String?
    package let discard: String

    package init(_ buffers: [UnsavedBuffer], quitting: Bool) {
        let files = buffers.filter { !$0.running }.map(Self.title)
        let running = buffers.filter(\.running).map(\.name)
        let verb = quitting ? "Quit" : "Close"
        func list(_ names: [String]) -> String {
            names.prefix(8).map { "• \($0)" }.joined(separator: "\n")
                + (names.count > 8 ? "\n…and \(names.count - 8) more" : "")
        }
        var details: [String] = []
        if files.count == 1 {
            title = "Do you want to save the changes to \(files[0])?"
        } else if files.isEmpty && !running.isEmpty {
            title =
                running.count == 1
                ? "“\(running[0])” is still running." : "\(running.count) programs are still running."
            details.append(
                (running.count == 1 ? "" : list(running) + "\n\n")
                    + "\(verb == "Quit" ? "Quitting" : "Closing") stops \(running.count == 1 ? "it" : "them").")
        } else {
            title = files.isEmpty ? "You have unsaved changes." : "\(files.count) files have unsaved changes."
            if !files.isEmpty { details.append(list(files)) }
        }
        if !files.isEmpty || running.isEmpty { details.append("Your changes will be lost if you don’t save them.") }
        if !files.isEmpty && !running.isEmpty { details.append("Still running, and stopped too:\n" + list(running)) }
        self.details = details.joined(separator: "\n\n")
        save = files.isEmpty ? nil : files.count == 1 ? "Save" : "Save All"
        discard = files.isEmpty && !running.isEmpty ? "\(verb) Anyway" : "\(verb) Without Saving"
    }

    private static func title(_ buffer: UnsavedBuffer) -> String {
        buffer.name.isEmpty ? "the untitled file" : "“\((buffer.name as NSString).lastPathComponent)”"
    }
}
