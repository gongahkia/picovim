import Foundation
import IsolatedNeovim
import Testing

@testable import PicoVimCore

@Suite(.serialized)
struct LifecycleTests {
    @Test func missingExecutableAndInvalidDimensionsFailBeforeLaunch() async {
        let path = "/missing/picovim/nvim"
        await #expect(throws: NeovimError.executableNotFound(path)) {
            try await NeovimSession.launch(executable: URL(fileURLWithPath: path), environment: [:])
        }
        await #expect(throws: NeovimError.self) {
            try await NeovimSession.launch(environment: [:], width: .max, height: .max)
        }
    }

    @Test func refusedQuitAndInvalidWindowLeaveTheSessionUsable() async throws {
        try await withEditor { editor in
            let buffer = try #require(try await editor.state().listedBuffers.first?.id)
            do {
                try await editor.show(buffer, in: WindowID(rawValue: 987654))
                Issue.record("Neovim accepted a nonexistent window")
            } catch NeovimError.rpc(let method, _, let message) {
                #expect(method == "nvim_win_set_buf")
                #expect(message.contains("987654"))
            }

            try await editor.input("iKeep these edits<Esc>")
            _ = try await nextMatch(in: editor.frames, "unsaved edit") {
                $0.rows[0].map(\.text).joined().hasPrefix("Keep these edits")
            }
            do {
                try await editor.shutdown()
                Issue.record("normal quit discarded an unsaved change")
            } catch NeovimError.rpc(let method, _, let message) {
                #expect(method == "nvim_command")
                #expect(message.contains("E37") || message.contains("E162"))
            }
            #expect(try await editor.lines(in: buffer, from: 0, to: 1) == ["Keep these edits"])
            try await editor.input("u")
            _ = try await nextMatch(in: editor.frames, "undo") { $0.rows[0][0].text == " " }
            try await editor.shutdown()
            try await editor.shutdown()
            await #expect(throws: NeovimError.closed) { try await editor.state() }
            var iterator = editor.frames.makeAsyncIterator()
            while try await iterator.next() != nil {}
        }
    }

    @Test func unsolicitedExitFailsThePendingRPCAndBothStreamsWithDiagnostics() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch()
            _ = try await nextMatch(in: editor.frames, "initial frame")
            let code = """
                io.stderr:write(string.rep('x', 131072) .. 'exit marker')
                io.stderr:flush()
                os.exit(23)
                """
            let failure: NeovimError
            do {
                try await editor.rpc.call("nvim_exec_lua", [.string(code), .array([])])
                Issue.record("abrupt exit unexpectedly returned an RPC result")
                return
            } catch let error as NeovimError {
                guard case .exited(let status, let signaled, let stderr) = error else { throw error }
                #expect(status == 23 && !signaled)
                #expect(stderr.utf8.count == 4096)
                #expect(stderr.hasSuffix("exit marker"))
                failure = error
            }
            await #expect(throws: failure) { try await editor.state() }
            await #expect(throws: failure) { for try await _ in editor.frames {} }
            await #expect(throws: failure) { for try await _ in editor.bufferEvents {} }
        }
    }

    @Test func signaledNeovimReportsTheSignal() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch()
            _ = try await nextMatch(in: editor.frames, "initial frame")
            do {
                try await editor.rpc.call(
                    "nvim_exec_lua", [.string("vim.uv.kill(vim.fn.getpid(), 9)"), .array([])])
                Issue.record("killed Neovim unexpectedly returned an RPC result")
            } catch NeovimError.exited(let signal, let signaled, _) {
                #expect(signal == SIGKILL)
                #expect(signaled)
            }
        }
    }

    private func withPeer(
        _ behavior: String, _ body: (URL, [String: String], URL) async throws -> Void
    ) async throws {
        // Keep the peer outside the app's demo bundle. Launching a freshly
        // written script can race parallel process creation on Linux (ETXTBSY).
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let peer = tests.appendingPathComponent("Fixtures/rpc-peer.sh")
        try await withProfile { profile in
            var environment = profile.environment
            environment["PICOVIM_TEST_PEER"] = behavior
            try await body(peer, environment, profile.root)
            let pidText = try String(contentsOf: profile.root.appendingPathComponent("child.pid"), encoding: .utf8)
            let pid = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
            let deadline = ContinuousClock.now + .seconds(2)
            while kill(pid, 0) == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
        }
    }

    @Test func stalledHandshakeTerminatesTheLaunchedChild() async throws {
        try await withPeer("stall") { peer, environment, root in
            // Under a parallel suite the shell can take over 0.5 s to write
            // its PID, so allow it time to start before the handshake times out.
            await #expect(throws: NeovimError.timeout("nvim_get_api_info")) {
                try await NeovimSession.launch(
                    executable: peer, environment: environment, directory: root, requestTimeout: 2)
            }
        }
    }

    @Test func blockedDisposableQuitReapsItsChildBeforeRemovingTheProfile() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch(timeout: 1)
            _ = try await nextMatch(in: editor.frames, "disposable editor")
            let number = try await editor.lua(
                """
                vim.api.nvim_create_autocmd('VimLeavePre', {once=true, callback=function()
                  vim.uv.sleep(6000)
                end})
                return vim.fn.getpid()
                """
            ).number
            let pid = try #require(Int32(exactly: number))
            await #expect(throws: NeovimError.timeout("nvim_command")) {
                try await editor.discardFixture()
            }
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
        }
    }

    @Test(arguments: [false, true])
    func disconnectedLiveChildEndsPendingRequestsAndBothStreams(replyBeforeDisconnect: Bool) async throws {
        try await withPeer(replyBeforeDisconnect ? "reply" : "disconnect") { peer, environment, root in
            let rpc = try await RPCConnection.start(
                executable: peer, environment: environment, directory: root, timeout: 0.5)
            defer { rpc.abort() }
            // The disconnect deadline measures RPC behavior. Starting the
            // shell and its reader can itself exceed 500 ms on a busy runner.
            let request = root.appendingPathComponent("request.bin")
            try await withTimeout(.seconds(2), "disconnect peer readiness") {
                while !FileManager.default.fileExists(atPath: request.path) {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            let failure = NeovimError.transport("Neovim closed its RPC channel without exiting")
            if replyBeforeDisconnect {
                #expect(try await rpc.call("nvim_eval", [.string("1")]) == .int(1))
            } else {
                await #expect(throws: failure) { try await rpc.call("nvim_get_api_info") }
            }
            await #expect(throws: failure) { try await nextMatch(in: rpc.frames, "frame stream closed") }
            await #expect(throws: failure) { try await nextMatch(in: rpc.bufferEvents, "buffer stream closed") }
            await #expect(throws: failure) { try await rpc.call("nvim_input", [.string("a")]) }
            let method = replyBeforeDisconnect ? "nvim_eval" : "nvim_get_api_info"
            let arguments: [Value] = replyBeforeDisconnect ? [.string("1")] : []
            let sent = try Value.array([.int(0), .int(1), .string(method), .array(arguments)]).encoded()
            #expect(try Data(contentsOf: request) == sent)
        }
    }

    @Test func exitWithUnreadInputPreservesTheStatusAndDiagnostic() async throws {
        // Close with both a partial request on the socket and a pending write.
        try await withPeer("reset") { peer, environment, root in
            let rpc = try await RPCConnection.start(
                executable: peer, environment: environment, directory: root, timeout: 2)
            defer { rpc.abort() }
            let failure = NeovimError.exited(status: 17, signaled: false, stderr: "early exit\n")
            await #expect(throws: failure) {
                try await rpc.call("nvim_input", [.binary(Data(repeating: 65, count: 1_048_576))])
            }
            await #expect(throws: failure) { try await nextMatch(in: rpc.frames, "failed frame stream") }
        }
    }

    @Test func startupErrorCanBeDismissedAndEditingResumes() async throws {
        try await withEditor(config: "error('invalid startup fixture')") { editor in
            _ = try await nextMatch(in: editor.frames, "startup error prompt") {
                $0.rows.contains { $0.map(\.text).joined().contains("Press ENTER") }
            }
            try await editor.input("<CR>")
            let message = try await editor.rpc.call("nvim_eval", [.string("v:errmsg")]).text
            #expect(message.contains("invalid startup fixture"))
            try await editor.input("iRecovered<Esc>")
            _ = try await nextMatch(in: editor.frames, "editing after startup error") {
                $0.rows[0].map(\.text).joined().hasPrefix("Recovered")
            }
        }
    }

    @Test func startupPromptIsVisibleAndAcceptsInput() async throws {
        try await withEditor(config: "vim.g.answer = vim.fn.input('Startup question: ')") { editor in
            _ = try await nextMatch(in: editor.frames, "startup question") { frame in
                frame.rows.contains { $0.map(\.text).joined().contains("Startup question:") }
            }
            try await editor.input("answer<CR>")
            let answer = try await editor.rpc.call("nvim_get_var", [.string("answer")])
            #expect(answer == .string("answer"))
        }
    }

    @Test func quitCannotOvertakeAcceptedInputDuringSlowStartup() async throws {
        // This nested event loop services RPCs before interpreting queued keys.
        let config = """
            vim.g.slow_init = true
            vim.wait(4000, function() return vim.g.resume_init end, 10)
            vim.g.slow_init = false
            """
        try await withEditor(config: config) { editor in
            let waiting = try await editor.rpc.call("nvim_get_var", [.string("slow_init")])
            try #require(waiting == .bool(true))
            try await editor.input("iStill queued<Esc>")
            do {
                try await editor.shutdown()
                Issue.record("quit discarded accepted keys before Neovim could apply them")
                return
            } catch NeovimError.rpc(let method, _, let message) {
                #expect(method == "nvim_command")
                #expect(message.contains("queued input"))
            }
            try await editor.rpc.call("nvim_set_var", [.string("resume_init"), .bool(true)])
            _ = try await nextMatch(in: editor.frames, "edit after startup") {
                $0.rows[0].map(\.text).joined().hasPrefix("Still queued")
            }
            #expect(try await editor.state().listedBuffers.first?.modified == true)
        }
    }

    @Test func lateResponsesDoNotSatisfyOtherRequests() async throws {
        try await withProfile { profile in
            let editor = try await profile.launch(timeout: 1)
            let prompt = Task {
                try await editor.rpc.call("nvim_eval", [.string("input('Wait here: ')")])
            }
            _ = try await nextMatch(in: editor.frames, "blocking prompt") {
                $0.rows.contains { $0.map(\.text).joined().contains("Wait here:") }
            }
            // Neovim can service nested requests while waiting in input().
            await #expect(throws: NeovimError.timeout("nvim_exec_lua")) {
                try await editor.rpc.call("nvim_exec_lua", [.string("return vim.fn.getcharstr()"), .array([])])
            }
            await #expect(throws: NeovimError.timeout("nvim_eval")) { try await prompt.value }
            try await editor.input("late<CR>")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 1...16 {
                    group.addTask {
                        let result = try await editor.rpc.call("nvim_eval", [.string(String(index))])
                        #expect(result == .int(index))
                    }
                }
                try await group.waitForAll()
            }
            try await editor.shutdown()
        }
    }

    @Test func blockingPluginRequestGetsAnErrorInsteadOfDeadlocking() async throws {
        try await withEditor { editor in
            let code = """
                local ok, reason = pcall(vim.rpcrequest, ..., 'unknown_client_method')
                return { ok, tostring(reason) }
                """
            let result = try await editor.rpc.call(
                "nvim_exec_lua", [.string(code), .array([.int(editor.capabilities.channel)])]
            ).elements(2)
            #expect(result[0] == .bool(false))
            #expect(try result[1].text.contains("unknown_client_method"))
            #expect(try await editor.state().tabpages.count == 1)
        }
    }
}
