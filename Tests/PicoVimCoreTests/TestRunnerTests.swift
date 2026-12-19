import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

struct TestRunnerTests {
    @Test func reportsWhetherNeotestIsThereAndSetUp() async throws {
        try await withEditor { editor in
            let missing = try await editor.testTree()
            #expect(!missing.loaded && missing.items.isEmpty)
            // Installed but never set up: neotest's consumers do not exist yet.
            _ = try await editor.lua(
                "package.loaded.neotest = setmetatable({}, { __index = function() return nil end })")
            let unset = try await editor.testTree()
            #expect(unset.loaded && !unset.ready)
            let error = try await editor.test(.runAll)
            #expect(error?.contains("nil") == true, "a missing consumer comes back as an error, not a crash")
        }
    }

    @Test func filesAndFoldersTakeTheMostTellingStatusBelowThem() {
        let tree = TestTree(items: [
            .init(id: "/p", name: "p", kind: "dir", depth: 0),
            .init(id: "/p/a", name: "a", kind: "file", depth: 1),
            .init(id: "/p/a::x", name: "x", kind: "test", depth: 2, status: .passed),
            .init(id: "/p/a::y", name: "y", kind: "test", depth: 2, status: .running),
            .init(id: "/p/b", name: "b", kind: "file", depth: 1),
            .init(id: "/p/b::z", name: "z", kind: "test", depth: 2, status: .failed),
            .init(id: "/p/c", name: "c", kind: "file", depth: 1),
            .init(id: "/p/c::w", name: "w", kind: "test", depth: 2),
        ])
        #expect(tree.items.map(\.status) == [.failed, .running, .passed, .running, .failed, .failed, .none, .none])
    }
}
