import Foundation

/// Neovim configurations that File ▸ New Window With Profile offers: folders
/// in the config directory (`$XDG_CONFIG_HOME`, or `~/.config`) holding an
/// `init.lua` or `init.vim`, other than the default `nvim`.
package func configProfiles(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: String = NSHomeDirectory()
) -> [String] {
    let root = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/.config"
    let files = FileManager.default
    guard let names = try? files.contentsOfDirectory(atPath: root) else { return [] }
    return names.filter { name in
        name != "nvim" && !name.hasPrefix(".") && LaunchOptions.validProfile(name)
            && ["init.lua", "init.vim"].contains { files.fileExists(atPath: "\(root)/\(name)/\($0)") }
    }
    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}
