import Darwin
import Foundation

/// A Neovim listening on its default socket, for File ▸ Connect to Neovim.
package struct RunningServer: Equatable, Sendable {
    package let address: String
    package let pid: Int32
    /// The process's working directory, when macOS reports it.
    package let directory: String?
}

/// Neovim's default servers on macOS (`$TMPDIR/nvim.$USER/*/nvim.PID.0`),
/// leaving out dead processes and PicoVim's own embedded ones.
package func runningServers(
    temporary: String = NSTemporaryDirectory(), user: String = NSUserName(), parent: Int32 = getpid()
) -> [RunningServer] {
    let root = (temporary as NSString).appendingPathComponent("nvim.\(user)")
    let files = FileManager.default
    var result: [RunningServer] = []
    for folder in (try? files.contentsOfDirectory(atPath: root)) ?? [] {
        let directory = (root as NSString).appendingPathComponent(folder)
        for name in (try? files.contentsOfDirectory(atPath: directory)) ?? [] {
            let parts = name.split(separator: ".")
            guard parts.count == 3, parts[0] == "nvim", let pid = Int32(parts[1]), pid > 1 else { continue }
            let path = (directory as NSString).appendingPathComponent(name)
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, kill(pid, 0) == 0 || errno == EPERM
            else { continue }
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size, Int32(bsd.pbi_ppid) == parent { continue }
            result.append(RunningServer(address: path, pid: pid, directory: workingDirectory(of: pid)))
        }
    }
    return result.sorted { $0.pid < $1.pid }
}

private func workingDirectory(of pid: Int32) -> String? {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
    let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
    return path.isEmpty ? nil : path
}
