import Testing

@testable import PicoVimCore
@testable import PicoVimPresentation

struct FileStatusLabelTests {
    @Test func labelsReadLikeAMacEditor() {
        let status = FileStatus(encoding: "utf-8", format: "dos", spaces: true, width: 2, language: "typescript")
        #expect(FileStatusLabels.encoding(status) == "UTF-8")
        #expect(FileStatusLabels.format(status) == "CRLF")
        #expect(FileStatusLabels.indent(status) == "Spaces: 2")
        #expect(FileStatusLabels.language(status.language) == "TypeScript")
        let other = FileStatus(
            encoding: "latin1", format: "unix", spaces: false, width: 8, language: "", byteOrderMark: true)
        #expect(FileStatusLabels.encoding(other) == "Western with BOM")
        #expect(FileStatusLabels.format(other) == "LF")
        #expect(FileStatusLabels.indent(other) == "Tab Size: 8")
        #expect(FileStatusLabels.language("") == "Plain Text" && FileStatusLabels.language("zig") == "Zig")
        // An encoding outside the list shows Neovim's own name.
        #expect(
            FileStatusLabels.encoding(
                FileStatus(encoding: "cp437", format: "unix", spaces: true, width: 4, language: "c")) == "CP437")
    }
}
