import AppKit

/// The Services menu's PicoVim entries, as Info.plist's NSServices names them.
@MainActor
final class ServicesProvider: NSObject {
    var newBuffer: (String) -> Void = { _ in }
    var windowHere: ([String]) -> Void = { _ in }

    /// New PicoVim Buffer With Selection: selected text from any app.
    @objc func newBufferWithSelection(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            error.pointee = "No text was selected." as NSString
            return
        }
        newBuffer(text)
    }

    /// New PicoVim Window Here: a folder (or a file's folder) from Finder.
    @objc func openWindowHere(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls =
            pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let folders = urls.map { url in
            var folder: ObjCBool = false
            let isFolder = FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
            return isFolder ? url.path : url.deletingLastPathComponent().path
        }
        guard !folders.isEmpty else {
            error.pointee = "No folder was selected." as NSString
            return
        }
        windowHere(Array(Set(folders)).sorted())
    }
}
