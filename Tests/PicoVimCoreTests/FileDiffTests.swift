import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct FileDiffTests {
    private func file(_ body: String) throws -> FileDiff {
        try #require(FileDiff.parse(Data(("diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n" + body).utf8)).first)
    }

    /// Dropping a branch re-indents what it held. Git pairs a bracket in the
    /// middle by accident; only the branch itself may read as removed.
    @Test func onlyTheRemovedBranchReadsAsRemoved() throws {
        let diff = try file(
            """
            @@ -10,14 +20,9 @@ async function create(
                 if (!key) {
            -        if (defer) {
            -            log('deferred')
            -        } else {
            -            write('starting login')
            -            const ok = await login()
            -            if (!ok) {
            -                exit(1)
            -            }
            -            started = true
            -            ready()
            +        write('starting login')
            +        const ok = await login()
            +        if (!ok) {
            +            exit(1)
                     }
            +        started = true
            +        ready()
                 }
             }

            """)
        let hunk = try #require(diff.hunks.first)
        #expect(hunk.title == "async function create(")
        let removed = hunk.lines.filter { $0.kind == .removed }
        let added = hunk.lines.filter { $0.kind == .added }
        #expect(
            removed.filter { $0.repeated == nil }.map { $0.text.trimmingCharacters(in: .whitespaces) }
                == ["if (defer) {", "log('deferred')", "} else {", "}"])
        #expect(added.count == 7 && added.allSatisfy { $0.repeated != nil })
        #expect(added.map(\.new) == Array(21...27))
        // The unchanged part starts at its own indentation.
        #expect(Set(removed.compactMap(\.repeated)) == [12])
        // One removed block, then one added, with no bracket between.
        let kinds = hunk.lines.map(\.kind)
        #expect(kinds.count == 21)
        #expect(kinds.first == .context)
        #expect(kinds.dropFirst().prefix(11).allSatisfy { $0 == .removed })
        #expect(kinds.dropFirst(12).prefix(7).allSatisfy { $0 == .added })
        #expect(kinds.dropFirst(19).allSatisfy { $0 == .context })
    }

    @Test func separateEditsStaySeparate() throws {
        let diff = try file("@@ -1,3 +1,3 @@\n-let a = 1\n+let a = 2\n \n-let b = 1\n+let b = 2\n")
        let lines = try #require(diff.hunks.first).lines
        #expect(lines.map(\.kind) == [.removed, .added, .context, .removed, .added])
        #expect(lines.allSatisfy { $0.repeated == nil })
        #expect(diff.added == 2 && diff.removed == 2)
    }

    @Test func aBlockMovedAcrossTheFileReadsAsMoved() throws {
        let block = ["func load() {", "    let data = read(path)", "    return decode(data)", "}"]
        let diff = try file(
            "@@ -1,5 +1,1 @@\n" + block.map { "-\($0)\n" }.joined() + " one\n@@ -40,1 +36,6 @@\n two\n"
                + block.map { "+    \($0)\n" }.joined() + "+brand new\n")
        #expect(diff.hunks[0].lines.filter { $0.kind == .removed }.allSatisfy { $0.repeated == 0 })
        #expect(diff.hunks[1].lines.filter { $0.repeated == nil }.map(\.text) == ["two", "brand new"])
        // A stray line that happens to match elsewhere is not a move.
        let stray = try file("@@ -1,2 +1,1 @@\n-return value\n one\n@@ -9,1 +8,2 @@\n two\n+return value\n")
        #expect(stray.hunks.flatMap(\.lines).allSatisfy { $0.repeated == nil })
    }

    @Test func gitsHeadersParse() throws {
        let raw = """
            diff --git a/old name.txt b/new name.txt
            similarity index 90%
            rename from old name.txt
            rename to new name.txt
            --- a/old name.txt\t
            +++ b/new name.txt\t
            @@ -1,2 +1,2 @@
            --- not a header
            +++ nor this
             same\r
            \\ No newline at end of file
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            --- a/gone.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye
            diff --git a/p.png b/p.png
            Binary files a/p.png and b/p.png differ
            diff --git "a/caf\\303\\251.txt" "b/caf\\303\\251.txt"
            --- "a/caf\\303\\251.txt"
            +++ "b/caf\\303\\251.txt"
            @@ -0,0 +1 @@ x
            +hi

            """
        let files = FileDiff.parse(Data(raw.utf8))
        #expect(files.map(\.path) == ["new name.txt", "gone.txt", "p.png", "café.txt"])
        #expect(files[0].from == "old name.txt")
        #expect(files[0].hunks[0].lines.map(\.text) == ["-- not a header", "++ nor this", "same"])
        #expect(files[0].hunks[0].lines.last?.noNewline == true)
        #expect(files[1].hunks[0].lines.map(\.kind) == [.removed])
        #expect(files[2].binary && files[2].hunks.isEmpty)
        let new = FileDiff(path: "n", contents: Data("a\r\nb".utf8))
        #expect(new.hunks[0].lines.map(\.text) == ["a", "b"] && new.hunks[0].lines[1].noNewline)
        #expect(FileDiff(path: "n", contents: Data([1, 0, 2])).binary)
        #expect(FileDiff(path: "n", contents: Data()).hunks.isEmpty)
    }

    private final class Trash: @unchecked Sendable {
        var items: [String: String] = [:]
        var fails = false
        func take(_ url: URL) throws {
            if fails { throw CocoaError(.fileWriteUnknown) }
            items[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func diffsDiscardsAndUnpushedCommitsInARealRepository() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-diff-\(UUID().uuidString)")
        let root = base.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        func git(_ arguments: String...) async { #expect(await Git.run(arguments, in: root).succeeded) }
        func write(_ name: String, _ text: String) throws {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func read(_ name: String) -> String? {
            try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
        }
        await git("init", "-q", "-b", "main")
        await git("config", "user.email", "test@example.invalid")
        await git("config", "user.name", "Test")
        // Settings that change git's output must not matter.
        await git("config", "diff.noprefix", "true")
        await git("config", "diff.external", "false")
        try write("a.txt", "one\ntwo\n")
        try write("a*.txt", "star\n")
        #expect(await Git.stage(["a.txt", "a*.txt"], in: root) == nil)
        #expect(await Git.commit("first", in: root) == nil)
        #expect(await Git.unpushed(root) == nil, "nowhere to push")
        await git("init", "-q", "--bare", base.appendingPathComponent("remote").path)
        await git("remote", "add", "origin", base.appendingPathComponent("remote").path)
        #expect(await Git.unpushed(root)?.count == 1, "no upstream: what no remote has")
        await git("push", "-q", "-u", "origin", "main")
        #expect(await Git.unpushed(root) == [])

        try write("a.txt", "one\n2\n")
        #expect(await Git.stage(["a.txt"], in: root) == nil)
        try write("a.txt", "one\n2\nthree\n")
        try write("a*.txt", "changed\n")
        try write("new.txt", "fresh\n")
        let status = try #require(await Git.status(root))
        let entry = try #require(status.entries.first { $0.path == "a.txt" })
        let star = try #require(status.entries.first { $0.path == "a*.txt" })
        let new = try #require(status.untracked.first)
        let staged = await Git.diff(entry, staged: true, in: root)
        #expect(staged?.path == "a.txt" && staged?.hunks.first?.lines.map(\.text) == ["one", "two", "2"])
        let unstaged = await Git.diff(entry, staged: false, in: root)
        #expect(unstaged?.added == 1 && unstaged?.removed == 0)
        #expect(await Git.diff(new, staged: false, in: root)?.hunks.first?.lines.map(\.text) == ["fresh"])
        let counts = await Git.counts(staged: true, in: root)
        #expect(counts["a.txt"]?.added == 1 && counts["a.txt"]?.removed == 1)
        #expect(await Git.contents(":a.txt", in: root) == Data("one\n2\n".utf8))

        // Discarding goes back to the staged text and keeps what went.
        let trash = Trash()
        trash.fails = true
        #expect(await Git.discard(entry, in: root, trash: trash.take) != nil)
        #expect(read("a.txt") == "one\n2\nthree\n", "nothing is discarded that could not be kept")
        trash.fails = false
        #expect(await Git.discard(star, in: root, trash: trash.take) == nil)
        #expect(read("a*.txt") == "star\n" && read("a.txt") == "one\n2\nthree\n", "a name is not a pattern")
        #expect(await Git.discard(entry, in: root, trash: trash.take) == nil)
        #expect(read("a.txt") == "one\n2\n" && trash.items["a.txt"] == "one\n2\nthree\n")
        #expect(await Git.discard(new, in: root, trash: trash.take) == nil)
        #expect(read("new.txt") == nil && trash.items["new.txt"] == "fresh\n")
        let after = try #require(await Git.status(root)?.entries.first)
        #expect(after.path == "a.txt" && after.staged && !after.changed)
        #expect(await Git.discard(after, in: root, trash: trash.take) == "Unstage it first")

        #expect(await Git.commit("second", in: root) == nil)
        let unpushed = try #require(await Git.unpushed(root))
        #expect(unpushed.count == 1)
        #expect(await Git.diff(commit: unpushed[0], in: root).map(\.path) == ["a.txt"])
    }

    @Test func commitsStillToPullAreThoseOfTheLastFetch() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-pull-\(UUID().uuidString)")
        let (mine, theirs) = (base.appendingPathComponent("mine"), base.appendingPathComponent("theirs"))
        let remote = base.appendingPathComponent("remote").path
        for folder in [mine, theirs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: base) }
        func git(_ root: URL, _ arguments: String...) async {
            let author = ["-c", "user.email=a@example.invalid", "-c", "user.name=A"]
            let result = await Git.run(author + arguments, in: root)
            #expect(result.succeeded, "\(arguments) \(result.error)")
        }
        await git(mine, "init", "-q", "--bare", "-b", "main", remote)
        await git(mine, "init", "-q", "-b", "main")
        #expect(await Git.incoming(mine) == nil, "no commit yet")
        await git(mine, "commit", "-q", "--allow-empty", "-m", "first")
        #expect(await Git.incoming(mine) == nil, "no upstream")
        await git(mine, "remote", "add", "origin", remote)
        await git(mine, "push", "-q", "-u", "origin", "main")
        let pushed = try #require(await Git.incoming(mine))
        #expect(pushed.commits.isEmpty && pushed.fetched == nil, "pushed, never fetched")

        await git(theirs, "clone", "-q", remote, ".")
        try "new\n".write(to: theirs.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        await git(theirs, "add", "new.txt")
        await git(theirs, "commit", "-q", "-m", "second")
        await git(theirs, "commit", "-q", "--allow-empty", "-m", "third")
        await git(theirs, "push", "-q")
        await git(mine, "commit", "-q", "--allow-empty", "-m", "mine")
        #expect(await Git.incoming(mine)?.commits.isEmpty == true, "unknown until a fetch")

        await git(mine, "fetch", "-q")
        let waiting = try #require(await Git.incoming(mine))
        #expect(waiting.commits.map(\.subject) == ["third", "second"])
        #expect(abs(try #require(waiting.fetched).timeIntervalSinceNow) < 60)
        #expect(await Git.unpushed(mine)?.count == 1, "both sides have moved on")
        #expect(await Git.log(mine).map(\.subject) == ["mine", "first"])
        #expect(await Git.diff(commit: waiting.commits[1].hash, in: mine).map(\.path) == ["new.txt"])
        // From a folder inside the repository too.
        let inside = mine.appendingPathComponent("inside")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(await Git.incoming(inside)?.fetched == waiting.fetched)

        await git(mine, "merge", "-q", "--no-edit", "@{upstream}")
        #expect(await Git.incoming(mine)?.commits.isEmpty == true)
    }

    @Test func linesTakeNeovimsColours() async throws {
        try await withEditor { editor in
            _ = try await editor.lua("vim.cmd('syntax on') vim.api.nvim_set_hl(0, '@keyword', { fg = 0x112233 })")
            let colors = try await editor.syntaxColors(path: "a.lua", text: "local x = 1\nlocal y = 2\n", rows: [2])
            #expect(colors.keys.sorted() == [2])
            #expect(colors[2]?.first == FileDiff.Span(start: 0, end: 5, color: 0x112233))
            // No parser ships for shell: its syntax file answers.
            _ = try await editor.lua("vim.api.nvim_set_hl(0, 'Comment', { fg = 0x445566 })")
            let shell = try await editor.syntaxColors(path: "a.sh", text: "# note\n", rows: [1])
            #expect(shell[1]?.contains { $0.color == 0x445566 } == true)
            #expect(try await editor.syntaxColors(path: "a.unknownkind", text: "x\n", rows: [1]).isEmpty)
            #expect(try await editor.lua("return #vim.api.nvim_list_bufs()") == .int(1))
        }
    }
}
