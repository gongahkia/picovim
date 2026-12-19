import Foundation
import PicoVimPresentation
import Testing

@testable import PicoVimCore

/// Attaching to a Neovim started elsewhere with --listen.
struct ConnectTests {
    /// A headless `nvim --clean --listen ADDRESS`, stopped when the test ends.
    private func server(_ address: String) throws -> Process {
        let process = Process()
        process.executableURL = try NeovimSession.resolveExecutable(
            nil, environment: ProcessInfo.processInfo.environment)
        process.arguments = ["--clean", "--headless", "--listen", address]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private func connect(_ address: String) async throws -> NeovimSession {
        for _ in 0..<100 {
            if let session = try? await NeovimSession.connect(address: address) { return session }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try await NeovimSession.connect(address: address)
    }

    @Test func readsAddresses() {
        #expect(EmbeddedProcess.tcp("localhost:6666")! == ("localhost", "6666"))
        #expect(EmbeddedProcess.tcp(":7000")! == ("localhost", "7000"))
        #expect(EmbeddedProcess.tcp("[::1]:7000")! == ("::1", "7000"))
        #expect(EmbeddedProcess.tcp("/tmp/nvim.sock") == nil)
        #expect(EmbeddedProcess.tcp("~/nvim:sock") == nil)
        #expect(EmbeddedProcess.tcp("host:") == nil)
    }

    @Test func aSocketServerOutlivesTheWindowUntilItQuits() async throws {
        // Short: macOS limits socket paths to 104 bytes.
        let socket = "/tmp/pv-\(UUID().uuidString.prefix(8)).sock"
        let process = try server(socket)
        defer { if process.isRunning { process.terminate() } }

        let first = try await connect(socket)
        #expect(first.remote)
        _ = try await first.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'kept' })")
        var frames = first.frames.makeAsyncIterator()
        #expect(try await frames.next() != nil)
        try await first.detach()
        #expect(process.isRunning)

        // A second window finds the same buffer, then quits the server.
        let second = try await connect(socket)
        #expect(try await second.lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)") == .array([.string("kept")]))
        var ended = second.frames.makeAsyncIterator()
        try await second.shutdown(discardChanges: true)
        // The socket closing ends the window's frames without an error.
        while try await ended.next() != nil {}
        process.waitUntilExit()
        #expect(!process.isRunning)
    }

    @Test func connectsOverTCP() async throws {
        let port = Int.random(in: 40000..<60000)
        let process = try server("127.0.0.1:\(port)")
        defer { if process.isRunning { process.terminate() } }
        let session = try await connect("127.0.0.1:\(port)")
        #expect(try await session.lua("return 6 * 7") == .int(42))
        try await session.detach()
    }

    @Test func aMissingServerFailsClearly() async throws {
        await #expect(throws: NeovimError.self) {
            _ = try await NeovimSession.connect(address: "/tmp/pv-missing-\(UUID().uuidString.prefix(6)).sock")
        }
    }
}

struct RunningServerTests {
    /// Binds a Unix socket at `path`, as a listening Neovim would.
    private func listen(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        return fd
    }

    @Test func findsLiveDefaultSocketsOnly() throws {
        let temporary = "/tmp/pv-\(UUID().uuidString.prefix(6))"
        let folder = "\(temporary)/nvim.tester/abc123"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        let me = getpid()
        let live = try listen(at: "\(folder)/nvim.\(me).0")
        defer { close(live) }
        let dead = try listen(at: "\(folder)/nvim.999999.0")
        defer { close(dead) }
        FileManager.default.createFile(atPath: "\(folder)/nvim.\(getppid()).0", contents: Data())  // not a socket

        let found = runningServers(temporary: temporary, user: "tester", parent: -1)
        #expect(found.map(\.address) == ["\(folder)/nvim.\(me).0"])
        #expect(found.first?.directory == FileManager.default.currentDirectoryPath)
        // A process whose parent is PicoVim is one of its own windows.
        #expect(runningServers(temporary: temporary, user: "tester", parent: getppid()).isEmpty)
    }

    @Test func serverAddressesStandAlone() throws {
        let parse = { (arguments: [String]) in
            try LaunchOptions.parse(arguments, workingDirectory: "/w") { _ in false }
        }
        #expect(try parse(["--server", "localhost:6666"]).server == "localhost:6666")
        #expect(try parse(["--server", "sock"]).server == "/w/sock")
        #expect(try parse(["--server", "~/s.sock"]).server == "~/s.sock")
        #expect(try parse(["--server", "a:1"]).forwarded == ["--server", "a:1"])
        #expect(throws: LaunchOptions.Failure.self) { try parse(["--server", "a:1", "file.txt"]) }
        #expect(throws: LaunchOptions.Failure.self) { try parse(["--server", "a:1", "--profile", "x"]) }
    }
}
