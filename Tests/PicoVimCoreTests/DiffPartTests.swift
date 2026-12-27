import Foundation
import Testing

@testable import PicoVimCore

struct DiffPartTests {
    private final class Trash: @unchecked Sendable {
        var items: [String] = []
        var fails = false
        func take(_ url: URL) throws {
            if fails { throw CocoaError(.fileWriteUnknown) }
            items.append(try String(contentsOf: url, encoding: .utf8))
        }
    }

    /// A repository with one committed file.
    private func repository(
        _ name: String, _ text: String, _ body: (URL, (String) throws -> Void, () async -> String?) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("picovim-part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for arguments in [
            ["init", "-q", "-b", "main"], ["config", "user.email", "test@example.invalid"],
            ["config", "user.name", "Test"], ["config", "core.autocrlf", "false"],
        ] { #expect(await Git.run(arguments, in: root).succeeded) }
        func write(_ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }
        func index() async -> String? {
            await Git.contents(":" + name, in: root).map { String(decoding: $0, as: UTF8.self) }
        }
        try "kept\n".write(to: root.appendingPathComponent("other"), atomically: true, encoding: .utf8)
        if !text.isEmpty { try write(text) }
        #expect(await Git.run(["add", "-A"], in: root).succeeded)
        #expect(await Git.commit("first", in: root) == nil)
        try await body(root, write, index)
    }

    /// Applies the lines `chosen` picks out of the file's diff.
    private func apply(
        _ action: DiffPart.Action, in root: URL, trash: Trash = Trash(), _ chosen: (FileDiff.Line) -> Bool
    ) async throws -> String? {
        let entry = try #require(await Git.status(root)?.entries.first)
        let shown = try #require(await Git.diff(entry, staged: action == .unstage, in: root))
        let part = DiffPart(shown.hunks.flatMap(\.lines).filter(chosen))
        return await Git.apply(action, part, of: entry, shown: shown, in: root, trash: trash.take)
    }

    @Test func stagesUnstagesAndDiscardsLines() async throws {
        let old = (1...20).map { "line \($0)\n" }.joined()
        try await repository("a file, *.txt", old) { root, write, index in
            let url = root.appendingPathComponent("a file, *.txt")
            func file() throws -> String { try String(contentsOf: url, encoding: .utf8) }
            let new = old.replacingOccurrences(of: "line 2\nline 3\n", with: "two\nthree\n")
                .replacingOccurrences(of: "line 18\n", with: "line 18\nmore\n")
            try write(new)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            // The second of two changed lines, which keeps its place.
            #expect(try await apply(.stage, in: root) { $0.old == 3 || $0.new == 3 } == nil)
            let half = old.replacingOccurrences(of: "line 3\n", with: "three\n")
            #expect(await index() == half)
            #expect(try file() == new, "staging leaves the file alone")
            #expect(try await apply(.stage, in: root) { $0.text == "more" } == nil)
            #expect(await index() == half.replacingOccurrences(of: "line 18\n", with: "line 18\nmore\n"))
            #expect(try await apply(.unstage, in: root) { $0.text == "more" } == nil)
            #expect(await index() == half)

            let trash = Trash()
            trash.fails = true
            #expect(try await apply(.discard, in: root, trash: trash) { $0.text == "more" } != nil)
            #expect(try file() == new, "nothing goes that could not be kept")
            trash.fails = false
            #expect(try await apply(.discard, in: root, trash: trash) { $0.text == "more" } == nil)
            #expect(try file() == new.replacingOccurrences(of: "more\n", with: ""))
            #expect(trash.items == [new])
            #expect(FileManager.default.isExecutableFile(atPath: url.path))
            #expect(await index() == half, "discarding leaves the index alone")
        }
    }

    /// A diff that is out of date changes nothing.
    @Test func refusesAnOldDiff() async throws {
        try await repository("a", "one\ntwo\n") { root, write, index in
            try write("one\n2\n3\n")
            let entry = try #require(await Git.status(root)?.entries.first)
            let shown = try #require(await Git.diff(entry, staged: false, in: root))
            try write("zero\none\n2\n3\n")
            let part = DiffPart(shown.hunks.flatMap(\.lines).filter { $0.text == "3" })
            for action in [DiffPart.Action.stage, .discard] {
                let error = await Git.apply(action, part, of: entry, shown: shown, in: root, trash: Trash().take)
                #expect(error?.contains("changed meanwhile") == true)
            }
            #expect(await index() == "one\ntwo\n")
        }
    }

    @Test func newFilesDeletionsAndLineEndings() async throws {
        try await repository("a", "") { root, write, index in
            try write("one\ntwo\nthree")
            #expect(try await apply(.discard, in: root) { $0.text == "two" } == nil)
            #expect(try String(contentsOf: root.appendingPathComponent("a"), encoding: .utf8) == "one\nthree")
            #expect(try await apply(.stage, in: root) { $0.text == "three" } == nil)
            #expect(await index() == "three", "an untracked file, partly staged")
            #expect(await Git.status(root)?.entries.first?.index == "A")
            #expect(try await apply(.stage, in: root) { _ in true } == nil)
            #expect(await index() == "one\nthree")
            #expect(try await apply(.unstage, in: root) { _ in true } == nil)
            #expect(await index() == nil, "all of a new file is the file")
        }
        try await repository("a", "one\ntwo\n") { root, _, index in
            try FileManager.default.removeItem(at: root.appendingPathComponent("a"))
            #expect(try await apply(.stage, in: root) { $0.text == "one" } == nil)
            #expect(await index() == "two\n")
            #expect(await Git.stage(["a"], in: root) == nil)
            #expect(try await apply(.unstage, in: root) { $0.text == "one" } == nil)
            #expect(await index() == "one\n", "a staged deletion, partly undone")
        }
        // Git keeps LF; the file on disk has CRLF.
        try await repository("a", "one\ntwo\nthree\nfour\n") { root, write, index in
            #expect(await Git.run(["config", "core.autocrlf", "true"], in: root).succeeded)
            try write("one\r\n2\r\nthree\r\n4\r\n")
            #expect(try await apply(.stage, in: root) { $0.text == "2" || $0.text == "two" } == nil)
            #expect(await index() == "one\n2\nthree\nfour\n")
            #expect(try await apply(.discard, in: root) { _ in true } == nil)
            try write("one\r\ntwo\r\nthree\r\n4\r\n")
            #expect(try await apply(.discard, in: root) { $0.text == "two" || $0.text == "2" } == nil)
            let bytes = try Data(contentsOf: root.appendingPathComponent("a"))
            #expect(String(decoding: bytes, as: UTF8.self) == "one\r\n2\r\nthree\r\n4\r\n")
        }
    }

    /// Any part staged and the rest staged after it is the whole file, and
    /// taking a part back undoes making it.
    @Test func anyPartAndTheRestMakeTheWhole() throws {
        var seed: UInt64 = 7
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for round in 0..<200 {
            var (old, new) = ("", "")
            var diff = RawDiff(Data())
            for _ in 0..<12 {
                let text = Data("\(random(5))\n".utf8)
                let (o, n) = (old.split(separator: "\n").count + 1, new.split(separator: "\n").count + 1)
                let kind = [FileDiff.Kind.context, .context, .removed, .added][random(4)]
                diff.lines.append(.init(kind: kind, old: o, new: n, bytes: text))
                if kind != .added { old += String(decoding: text, as: UTF8.self) }
                if kind != .removed { new += String(decoding: text, as: UTF8.self) }
            }
            let every = DiffPart(
                diff.lines.map { FileDiff.Line(kind: $0.kind, text: "", old: $0.old, new: $0.new) })
            #expect(diff.applying(every, to: Data(old.utf8), undo: false) == Data(new.utf8), "round \(round)")
            #expect(diff.applying(every, to: Data(new.utf8), undo: true) == Data(old.utf8), "round \(round)")
            var some = every
            some.removed = some.removed.filter { _ in random(2) == 0 }
            some.added = some.added.filter { _ in random(2) == 0 }
            var rest = every
            rest.removed.subtract(some.removed)
            rest.added.subtract(some.added)
            // Making one part is taking back the other.
            #expect(
                diff.applying(some, to: Data(old.utf8), undo: false)
                    == diff.applying(rest, to: Data(new.utf8), undo: true), "round \(round)")
        }
    }

    @Test func importantFilesComeFirst() {
        let paths = [
            "Package.resolved", "Tests/AppTests/UserTests.swift", "README.md", "Sources/App/Contests.swift",
            "Tests/Fixtures/a.json", "config.yaml", "Sources/App/User.swift", "web/app.min.js", "src/user_test.go",
        ]
        let sizes = ["Sources/App/User.swift": 40, "Sources/App/Contests.swift": 3]
        #expect(
            FileImportance.sorted(paths, path: { $0 }, size: { sizes[$0] ?? 0 }) == [
                "Sources/App/User.swift", "Sources/App/Contests.swift", "config.yaml", "README.md",
                "Tests/AppTests/UserTests.swift", "src/user_test.go", "Tests/Fixtures/a.json", "Package.resolved",
                "web/app.min.js",
            ])
    }
}
