import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

struct EmbeddedProcess {
    let process = Process()
    let channel: FileHandle
    let diagnostics: FileHandle

    init(executable: URL, arguments: [String] = [], environment: [String: String], directory: URL?) throws {
        // A private duplex pair gives the child ordinary stdin/stdout and lets
        // the parent suppress SIGPIPE locally without changing app signal handlers.
        var descriptors: [Int32] = [-1, -1]
        #if canImport(Darwin)
            let stream = SOCK_STREAM
        #else
            let stream = Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue)
        #endif
        guard socketpair(AF_UNIX, stream, 0, &descriptors) == 0 else { throw Self.systemError() }
        channel = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        #if canImport(Darwin)
            var enabled: Int32 = 1
            guard
                setsockopt(descriptors[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
                    == 0,
                fcntl(descriptors[0], F_SETFD, FD_CLOEXEC) == 0,
                fcntl(descriptors[1], F_SETFD, FD_CLOEXEC) == 0
            else { throw Self.systemError() }
        #endif

        let errors = Pipe()
        diagnostics = errors.fileHandleForReading
        for handle in [channel, diagnostics] {
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { throw Self.systemError() }
        }
        process.executableURL = executable
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        process.arguments = ["--embed"] + arguments
        process.standardInput = child
        process.standardOutput = child
        process.standardError = errors
    }

    func run() throws {
        defer { try? (process.standardInput as? FileHandle)?.close() }
        // Dispatch workers can pass a blocked SIGTERM to the launch thread.
        // Give the child a normal signal mask without changing process-wide handlers.
        var empty = sigset_t()
        var previous = sigset_t()
        sigemptyset(&empty)
        let result = pthread_sigmask(SIG_SETMASK, &empty, &previous)
        guard result == 0 else { throw NeovimError.transport(String(cString: strerror(result))) }
        defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
        try process.run()
    }

    #if os(Linux)
        // swift-corelibs releases its process source in waitUntilExit(), which
        // also creates a thread-local RunLoop. Join its cleanup before reporting
        // completion. Foundation invokes this handler on a detached thread.
        static func releaseRunLoop(of process: Process) {
            var worker = pthread_t()
            let reference = Unmanaged.passRetained(process)
            let result = pthread_create(
                &worker, nil,
                { context in
                    let child = Unmanaged<Process>.fromOpaque(context!).takeRetainedValue()
                    child.waitUntilExit()
                    return nil
                }, reference.toOpaque())
            guard result == 0 else {
                reference.takeRetainedValue().waitUntilExit()
                return
            }
            pthread_join(worker, nil)
        }
    #endif

    // nil means temporarily unavailable, empty data means EOF.
    func readChunk(_ handle: FileHandle) throws -> Data? {
        var data = Data(count: 32 * 1024)
        while true {
            let count = data.withUnsafeMutableBytes { read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count >= 0 {
                data.count = count
                return data
            }
            // A peer exiting with unread input can reset the socket instead
            // of sending EOF. Its process status still determines the result.
            if handle === channel && errno == ECONNRESET { return Data() }
            if errno == EAGAIN || errno == EWOULDBLOCK { return nil }
            if errno != EINTR { throw Self.systemError() }
        }
    }

    // nil means the peer closed its input, zero means retry on writability.
    func writeChunk(_ bytes: Data) throws -> Int? {
        #if canImport(Darwin)
            let flags: Int32 = 0
        #else
            let flags = Int32(MSG_NOSIGNAL)
        #endif
        while true {
            let count = bytes.withUnsafeBytes { send(channel.fileDescriptor, $0.baseAddress, $0.count, flags) }
            if count >= 0 { return count }
            if errno == EPIPE || errno == ECONNRESET { return nil }
            if errno == EAGAIN || errno == EWOULDBLOCK { return 0 }
            if errno != EINTR { throw Self.systemError() }
        }
    }

    private static func systemError() -> NeovimError {
        .transport(String(cString: strerror(errno)))
    }
}
