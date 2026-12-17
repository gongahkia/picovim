import PicoVimCore
import PicoVimPresentation
import Testing

struct ProblemListTests {
    private let snapshot = ProblemSnapshot(
        diagnostics: [
            Problem(
                buffer: 2, path: "src/b.lua", line: 9, severity: .warning, message: "unused local x", source: "lua_ls"),
            Problem(buffer: 1, path: "src/a.lua", line: 20, severity: .error, message: "undefined global foo"),
            Problem(buffer: 1, path: "src/a.lua", line: 3, column: 5, severity: .hint, message: "use local"),
            Problem(buffer: 3, path: "", line: 1, severity: .info, message: "scratch"),
            Problem(buffer: 1, path: "src/a.lua", line: 3, column: 2, severity: .error, message: "syntax"),
        ],
        quickfix: [
            Problem(kind: .quickfix, buffer: 2, path: "src/b.lua", line: 4, severity: .none, message: "x =", index: 1),
            Problem(kind: .quickfix, buffer: 1, path: "src/a.lua", line: 1, severity: .none, message: "x", index: 2),
            Problem(kind: .quickfix, buffer: 2, path: "src/b.lua", line: 7, severity: .none, message: "x", index: 3),
        ],
        quickfixTitle: ":grep x", currentPath: "src/a.lua",
        location: [
            Problem(
                kind: .location, buffer: 1, path: "src/a.lua", line: 8, severity: .warning, message: "l1", index: 1),
            Problem(kind: .location, buffer: 1, path: "src/a.lua", line: 2, severity: .none, message: "l2", index: 2),
        ],
        locationTitle: ":lvimgrep l")

    private func paths(_ list: ProblemList) -> [String] {
        list.rows.map {
            switch $0 {
            case .file(let path, let count): "\(path.isEmpty ? "[No Name]" : path) (\(count))"
            case .problem(let p): "  \(p.line):\(p.column) \(p.message)"
            }
        }
    }

    @Test func diagnosticsGroupByFileInPositionOrderWithUnnamedLast() {
        let list = ProblemList(snapshot)
        #expect(
            paths(list) == [
                "src/a.lua (3)", "  3:2 syntax", "  3:5 use local", "  20:1 undefined global foo",
                "src/b.lua (1)", "  9:1 unused local x", "[No Name] (1)", "  1:1 scratch",
            ])
        #expect(list.summary == "2 errors, 1 warning, 1 info, 1 hint in 3 files")
        #expect(list.step(from: 0, by: 1) == 1)
        #expect(list.step(from: 3, by: 1) == 5)
        #expect(list.step(from: 5, by: -1) == 3)
        #expect(list.step(from: 7, by: 1) == nil)
    }

    @Test func filtersCombineScopeSeverityAndEveryWordOfTheQuery() {
        let current = ProblemList(snapshot, scope: .current)
        #expect(current.rows.count == 4)
        let errors = ProblemList(snapshot, severities: [.error])
        #expect(errors.summary == "2 errors in 1 file")
        let search = ProblemList(snapshot, query: "LUA_LS unused")
        #expect(paths(search) == ["src/b.lua (1)", "  9:1 unused local x"])
        #expect(ProblemList(snapshot, query: "nothing matches").rows.isEmpty)
        #expect(ProblemList(snapshot, query: "nothing matches").summary == "")
    }

    @Test func quickfixKeepsItsOrderWithAHeaderPerRun() {
        let list = ProblemList(snapshot, section: .quickfix)
        #expect(
            paths(list) == [
                "src/b.lua (1)", "  4:1 x =", "src/a.lua (1)", "  1:1 x", "src/b.lua (1)", "  7:1 x",
            ])
        #expect(list.summary == "3 items in 3 files")
    }

    @Test func theLocationListIsItsOwnSectionInItsOwnOrder() {
        let list = ProblemList(snapshot, section: .location)
        #expect(paths(list) == ["src/a.lua (2)", "  8:1 l1", "  2:1 l2"])
        #expect(list.summary == "1 warning in 1 file")
        #expect(ProblemList(ProblemSnapshot(), section: .location).rows.isEmpty)
        #expect(
            ProblemList.Section.allCases.map(\.rawValue) == [
                "Diagnostics", "Quickfix", "Location List", "TODOs", "Trouble",
            ])
    }

    @Test func largeListsStopAtTheLimitAndCountTheRest() {
        let many = (1...2500).map { Problem(buffer: 1, path: "big.c", line: $0, message: "e\($0)") }
        let list = ProblemList(ProblemSnapshot(diagnostics: many))
        #expect(list.rows.count == ProblemList.shownLimit + 1)
        #expect(list.hidden == 500)
        #expect(list.counts.errors == 2500)
    }

    @Test func todosAreGroupedByFileInLineOrder() {
        let snapshot = ProblemSnapshot()
        var withTodos = snapshot
        withTodos.todos = [
            Problem(kind: .todo, buffer: 0, path: "b.lua", line: 4, severity: .info, message: "later", source: "TODO"),
            Problem(
                kind: .todo, buffer: 0, path: "a.lua", line: 9, severity: .error, message: "broken", source: "FIXME"),
            Problem(kind: .todo, buffer: 0, path: "a.lua", line: 2, severity: .hint, message: "why", source: "NOTE"),
        ]
        let list = ProblemList(withTodos, section: .todos)
        #expect(list.rows.map(\.id) == ["f:a.lua", "ta.lua:2:1", "ta.lua:9:1", "f:b.lua", "tb.lua:4:1"])
        #expect(ProblemList(withTodos, section: .todos, severities: [.error]).rows.count == 2)
    }

    /// trouble.nvim's items keep Trouble's own order, filtered like the rest.
    @Test func troubleItemsKeepTroublesOrder() {
        var snapshot = ProblemSnapshot(currentPath: "src/a.lua")
        snapshot.troubleModes = ["diagnostics", "symbols"]
        snapshot.troubleMode = "symbols"
        snapshot.trouble = [
            Problem(kind: .trouble, buffer: 1, path: "src/a.lua", line: 9, severity: .none, message: "zeta", index: 1),
            Problem(kind: .trouble, buffer: 1, path: "src/a.lua", line: 2, severity: .none, message: "alpha", index: 2),
        ]
        #expect(paths(ProblemList(snapshot, section: .trouble)) == ["src/a.lua (2)", "  9:1 zeta", "  2:1 alpha"])
        #expect(paths(ProblemList(snapshot, section: .trouble, query: "alp")) == ["src/a.lua (1)", "  2:1 alpha"])
        #expect(ProblemList(ProblemSnapshot(), section: .trouble).rows.isEmpty)
    }
}
