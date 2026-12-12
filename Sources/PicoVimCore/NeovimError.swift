public enum NeovimError: Error, Equatable, Sendable, CustomStringConvertible {
    case executableNotFound(String)
    case incompatible(String)
    case malformed(String)
    case rpc(method: String, code: Int, message: String)
    case timeout(String)
    case transport(String)
    case exited(status: Int32, signaled: Bool, stderr: String)
    case closed

    public var description: String {
        switch self {
        case .executableNotFound(let name): "Cannot find executable \(name)"
        case .incompatible(let reason): "Incompatible Neovim: \(reason)"
        case .malformed(let reason): "Invalid Neovim message: \(reason)"
        case .rpc(let method, let code, let message): "\(method) [\(code)]: \(message)"
        case .timeout(let method): "Timed out waiting for \(method)"
        case .transport(let reason): "Neovim transport: \(reason)"
        case .exited(let status, let signaled, let stderr):
            "Neovim exited with \(signaled ? "signal" : "status") \(status)" + (stderr.isEmpty ? "" : "\n\(stderr)")
        case .closed: "Neovim session is closed"
        }
    }
}
