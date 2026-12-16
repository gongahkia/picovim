import Darwin
import Foundation

/// With `PICOVIM_TRACE_LAUNCH=1`, prints each launch stage to standard
/// error as milliseconds since the kernel started the process, so the
/// figures include dyld and runtime setup. Silent otherwise.
enum LaunchTrace {
    nonisolated(unsafe) private static var marked = Set<String>()
    private static let lock = NSLock()
    static let enabled = ProcessInfo.processInfo.environment["PICOVIM_TRACE_LAUNCH"] == "1"

    private static let processStart: Double? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
    }()

    /// Records a stage once per process.
    static func mark(_ stage: String) {
        guard enabled else { return }
        lock.lock()
        let first = marked.insert(stage).inserted
        lock.unlock()
        guard first, let start = processStart else { return }
        var now = timeval()
        gettimeofday(&now, nil)
        let elapsed = (Double(now.tv_sec) + Double(now.tv_usec) / 1e6 - start) * 1000
        FileHandle.standardError.write(Data(String(format: "picovim launch %7.1f ms  %@\n", elapsed, stage).utf8))
    }
}
