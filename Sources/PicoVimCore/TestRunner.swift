/// neotest's tests, for the Tests panel. neotest finds, runs and keeps the
/// results; this only mirrors them, and every action goes through neotest's
/// own public functions.
package struct TestTree: Sendable, Equatable {
    package enum Status: String, Sendable, Equatable {
        case none = ""
        case passed, failed, skipped, running

        /// The most telling of two: failed, running, passed, skipped.
        func merged(_ other: Status) -> Status {
            let order: [Status] = [.failed, .running, .passed, .skipped, .none]
            return order.first { $0 == self || $0 == other } ?? .none
        }
    }

    package struct Item: Sendable, Equatable {
        /// neotest's position id: a path for files and folders, the path and
        /// names joined with `::` for tests.
        package let id: String
        package let name: String
        /// neotest's position type: dir, file, namespace or test.
        package let kind: String
        package let path: String
        /// 1-based, 0 for folders.
        package let line: Int
        package let depth: Int
        package let adapter: String
        /// For tests and namespaces, from the signs neotest places in open
        /// files; for files and folders, the most telling status below them.
        package let status: Status

        package init(
            id: String, name: String, kind: String, path: String = "", line: Int = 0, depth: Int = 0,
            adapter: String = "", status: Status = .none
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.path = path
            self.line = line
            self.depth = depth
            self.adapter = adapter
            self.status = status
        }

        func with(status: Status) -> Item {
            Item(
                id: id, name: name, kind: kind, path: path, line: line, depth: depth, adapter: adapter, status: status)
        }
    }

    package struct Counts: Sendable, Equatable {
        package var total = 0
        package var passed = 0
        package var failed = 0
        package var skipped = 0
        package var running = 0

        package init(total: Int = 0, passed: Int = 0, failed: Int = 0, skipped: Int = 0, running: Int = 0) {
            self.total = total
            self.passed = passed
            self.failed = failed
            self.skipped = skipped
            self.running = running
        }
    }

    /// False when neotest is not installed.
    package let loaded: Bool
    /// False when neotest is installed but its `setup()` has not run.
    package let ready: Bool
    package let items: [Item]
    package let counts: Counts

    package init(loaded: Bool = true, ready: Bool = true, items: [Item] = [], counts: Counts = Counts()) {
        self.loaded = loaded
        self.ready = ready
        self.items = Self.rollUp(items)
        self.counts = counts
    }

    /// One line on what to do next, or why there is nothing to do.
    package var hint: String {
        if !loaded { return "neotest is not installed. Switch this panel off in Settings ▸ Native UI." }
        if !ready { return "neotest is installed but its setup() has not run." }
        if items.isEmpty { return "neotest looks for tests once one runs. ⌘R runs them all." }
        // neotest marks tests only in open files, so its totals can count
        // results no row here shows.
        let marked = items.count { $0.kind == "test" && [.passed, .failed, .skipped].contains($0.status) }
        if counts.running == 0, counts.passed + counts.failed + counts.skipped > marked {
            return "A test shows its result once its file is open. Double-click goes to it."
        }
        return "Return runs · ⌘O output · double-click goes to the test"
    }

    /// Gives each file and folder the most telling status of the items
    /// below it, in the depth-first order neotest lists them.
    private static func rollUp(_ items: [Item]) -> [Item] {
        var result = items
        for index in result.indices.reversed() where result[index].kind == "file" || result[index].kind == "dir" {
            var status = TestTree.Status.none
            var next = index + 1
            while next < result.count, result[next].depth > result[index].depth {
                status = status.merged(result[next].status)
                next += 1
            }
            if status != .none { result[index] = result[index].with(status: status) }
        }
        return result
    }

    init(_ value: Value) throws {
        guard case .map(let info) = value else { throw NeovimError.malformed("tests") }
        var items: [Item] = []
        if case .array(let list)? = info["items"] {
            for case .map(let item) in list.prefix(5000) {
                guard case .string(let id)? = item["id"], case .string(let name)? = item["name"],
                    case .string(let kind)? = item["kind"]
                else { continue }
                func string(_ key: String) -> String {
                    if case .string(let value)? = item[key] { return value }
                    return ""
                }
                func int(_ key: String) -> Int {
                    if case .int(let value)? = item[key] { return value }
                    return 0
                }
                items.append(
                    Item(
                        id: id, name: name, kind: kind, path: string("path"), line: int("line"), depth: int("depth"),
                        adapter: string("adapter"), status: Status(rawValue: string("status")) ?? .none))
            }
        }
        var counts = Counts()
        if case .map(let fields)? = info["counts"] {
            func int(_ key: String) -> Int {
                if case .int(let value)? = fields[key] { return value }
                return 0
            }
            counts = Counts(
                total: int("total"), passed: int("passed"), failed: int("failed"), skipped: int("skipped"),
                running: int("running"))
        }
        self.init(
            loaded: info["loaded"] == .bool(true), ready: info["ready"] == .bool(true), items: items, counts: counts)
    }
}

package enum TestAction: Sendable, Equatable {
    /// `neotest.run.run(id)`: a test, namespace, file or folder.
    case run(String)
    /// `neotest.run.run({ suite = true })`.
    case runAll
    /// `neotest.run.run_last()`.
    case runLast
    /// `neotest.run.stop()`.
    case stop
    /// `neotest.output.open({ position_id = id, enter = true })`.
    case output(String)
    /// Opens the file at the line in the current window.
    case open(path: String, line: Int)
}

extension NeovimSession {
    /// neotest's tests as its state consumer knows them. Requiring `neotest`
    /// lets a lazy loader set it up with the user's configuration first.
    package func testTree() async throws -> TestTree {
        try TestTree(try await rpc.call("nvim_exec_lua", [.string(Self.testTreeScript), .array([])]))
    }

    private static let testTreeScript = #"""
        local ok, neotest = pcall(require, 'neotest')
        if not ok or type(neotest) ~= 'table' then return { loaded = false } end
        local state = neotest.state
        if type(state) ~= 'table' or type(state.adapter_ids) ~= 'function' then
          return { loaded = true, ready = false }
        end
        local fn = vim.fn
        local signs = {}
        local function status_at(path, line)
          local buffer = fn.bufnr(path)
          if buffer < 0 then return '' end
          if not signs[buffer] then
            signs[buffer] = {}
            local placed = fn.sign_getplaced(buffer, { group = 'neotest-status' })[1]
            for _, sign in ipairs(placed and placed.signs or {}) do
              local status = sign.name:gsub('^neotest_', '')
              if status == 'passed' or status == 'failed' or status == 'skipped' or status == 'running' then
                signs[buffer][sign.lnum] = status
              end
            end
          end
          return signs[buffer][line] or ''
        end
        local items = {}
        local counts = { total = 0, passed = 0, failed = 0, skipped = 0, running = 0 }
        for _, adapter in ipairs(state.adapter_ids() or {}) do
          local found = state.status_counts(adapter)
          if found then
            for key in pairs(counts) do counts[key] = counts[key] + (found[key] or 0) end
          end
          local tree = state.positions(adapter)
          if tree then
            for _, node in tree:iter_nodes() do
              if #items >= 5000 then break end
              local position = node:data()
              local depth = 0
              for _ in node:iter_parents() do depth = depth + 1 end
              local line = position.range and (position.range[1] + 1) or 0
              local status = ''
              if position.type == 'test' or position.type == 'namespace' then
                status = status_at(position.path, line)
              end
              items[#items + 1] = { id = position.id, name = position.name, kind = position.type,
                path = position.path or '', line = line, depth = depth, adapter = adapter, status = status }
            end
          end
        end
        return { loaded = true, ready = true, items = items, counts = counts }
        """#

    /// Runs `action` through neotest; an error to show, or nil.
    package func test(_ action: TestAction) async throws -> String? {
        let (code, argument): (String, Value) =
            switch action {
            case .run(let id): ("require('neotest').run.run(...)", .string(id))
            case .runAll: ("require('neotest').run.run({ suite = true })", .null)
            case .runLast: ("require('neotest').run.run_last()", .null)
            case .stop: ("require('neotest').run.stop()", .null)
            case .output(let id): ("require('neotest').output.open({ position_id = ..., enter = true })", .string(id))
            case .open(let path, let line):
                (
                    """
                    local place = ...
                    vim.cmd.edit(vim.fn.fnameescape(place[1]))
                    local last = vim.api.nvim_buf_line_count(0)
                    vim.api.nvim_win_set_cursor(0, { math.min(math.max(place[2], 1), last), 0 })
                    vim.cmd('normal! zz')
                    """, .array([.string(path), .int(line)])
                )
            }
        let script = """
            local ok, message = pcall(function(...) \(code) end, ...)
            if ok then return vim.NIL end
            return tostring(message):gsub('^[^:]*:%d+: ', '')
            """
        let result = try await rpc.call("nvim_exec_lua", [.string(script), .array([argument])])
        if case .string(let error) = result { return error }
        return nil
    }
}
