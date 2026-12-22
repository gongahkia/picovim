import Foundation

/// How much of the tab chrome PicoVim draws natively.
package enum TabPolicy: String, Sendable, CaseIterable {
    /// Neovim's own tabline and composed grid, with no observation.
    case composed
    /// Only the native workspace bar.
    case workspaces
    /// The workspace bar and a file strip in each eligible split.
    case tabs

    package var observesWorkspace: Bool { self != .composed }
    package var fileStrips: Bool { self == .tabs }
}

/// One parsed `picovim` command line. Paths are absolute, so a request can be
/// forwarded to an instance running with a different working directory.
package struct LaunchOptions: Equatable, Sendable {
    package enum Mode: String, Sendable {
        case normal, demo, smoke, verify
    }

    package struct Failure: Error, Equatable, CustomStringConvertible {
        package let description: String
        init(_ description: String) { self.description = description }
    }

    package var mode = Mode.normal
    /// An explicit tab flag. nil defers to preferences.
    package var tabs: TabPolicy?
    /// Neovim options that come before the files, such as `+42` or `-O`.
    package var editorOptions: [String] = []
    package var files: [String] = []
    /// Neovim's working directory. nil uses the home folder.
    package var directory: String?
    /// Block the launcher until the window closes, as `git commit` expects.
    package var wait = false
    /// Internal: run as the command-line client of the app bundle.
    package var launcher = false
    /// Internal: the app was started by the launcher and must not open an
    /// untitled window of its own.
    package var service = false
    package var help = false
    /// The configuration Neovim loads, as `NVIM_APPNAME`: `~/.config/<profile>`.
    /// nil keeps the environment's own.
    package var profile: String?
    /// Attach to a Neovim already listening here instead of starting one.
    package var server: String?

    package init() {}

    /// Whether `name` is a usable `NVIM_APPNAME`: a relative folder name under
    /// the config directory, as Neovim requires.
    package static func validProfile(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("/") && !name.contains("\0")
            && !name.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
    }

    package static let usage = """
        Usage: picovim [options] [file ...]

          +N, +/pattern, +cmd   Run a Neovim command after loading the first file
          -c cmd                The same, as in Neovim (at most 10 commands)
          -o, -O, -p            Open the files in horizontal splits, vertical splits or tabpages
          -d                    Open the files in diff mode
          -R                    Open the files read-only
          -f, --wait            Wait until the window closes (for git and other tools)
          --cwd DIR             Start Neovim in DIR
          --profile NAME        Load the configuration in ~/.config/NAME (NVIM_APPNAME)
          --server ADDRESS      Attach to a running Neovim (nvim --listen ADDRESS): a socket or host:port.
                                Closing the window leaves it running
          --tabs                Native workspace bar and file strips
          --workspaces          Native workspace bar only
          --no-tabs             Neovim's own tabline
          --demo, --smoke       Disposable demo or smoke workspace
          --                    Treat every remaining argument as a file
          -h, --help            Show this help

        A single folder argument becomes Neovim's working directory.
        """

    /// Neovim options PicoVim forwards unchanged.
    private static let passthrough: Set<String> = ["-o", "-O", "-p", "-d", "-R"]

    package static func parse(
        _ arguments: [String], workingDirectory: String,
        isDirectory: (String) -> Bool = LaunchOptions.directoryExists
    ) throws -> LaunchOptions {
        var options = LaunchOptions()
        var explicitDirectory: String?
        var commands = 0
        var index = arguments.startIndex
        var onlyFiles = false
        func next(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.endIndex else { throw Failure("\(flag) needs a value") }
            return arguments[index]
        }
        while index < arguments.endIndex {
            let argument = arguments[index]
            defer { index += 1 }
            guard !argument.contains("\0") else { throw Failure("Arguments cannot contain NUL bytes") }
            if onlyFiles || argument == "-" || !(argument.hasPrefix("-") || argument.hasPrefix("+")) {
                guard !argument.isEmpty else { throw Failure("Empty file name") }
                guard argument != "-" || onlyFiles else { throw Failure("Reading from standard input is unsupported") }
                options.files.append(absolute(argument, in: workingDirectory))
                continue
            }
            switch argument {
            case "--": onlyFiles = true
            case "--demo": try options.set(.demo)
            case "--smoke": try options.set(.smoke)
            case "--smoke-test": try options.set(.verify)
            case "--tabs": try options.set(.tabs)
            case "--workspaces": try options.set(.workspaces)
            case "--no-tabs": try options.set(.composed)
            case "-f", "--wait", "--nofork": options.wait = true
            case "--launcher": options.launcher = true
            case "--service": options.service = true
            case "-h", "--help": options.help = true
            case "--server":
                let value = try next(argument)
                guard !value.isEmpty, !value.contains("\0") else { throw Failure("--server needs an address") }
                options.server =
                    value.hasPrefix("~") || value.contains(":") ? value : absolute(value, in: workingDirectory)
            case "--profile":
                let value = try next(argument)
                guard validProfile(value) else { throw Failure("--profile needs a folder name, such as nvim-minimal") }
                options.profile = value
            case "--cwd":
                let value = try next(argument)
                guard !value.isEmpty else { throw Failure("--cwd needs a folder") }
                explicitDirectory = absolute(value, in: workingDirectory)
            case "-c":
                let value = try next(argument)
                commands += 1
                options.editorOptions += ["-c", value]
            default:
                if argument.hasPrefix("+") {
                    commands += 1
                    options.editorOptions.append(argument)
                } else if passthrough.contains(argument) {
                    if !options.editorOptions.contains(argument) { options.editorOptions.append(argument) }
                } else {
                    throw Failure("Unknown option \(argument)")
                }
            }
        }
        // Neovim accepts at most ten +cmd and -c arguments together.
        guard commands <= 10 else { throw Failure("Neovim accepts at most 10 startup commands") }
        if options.server != nil,
            !options.files.isEmpty || !options.editorOptions.isEmpty || options.profile != nil
                || options.mode != .normal
        {
            throw Failure("--server attaches to a Neovim as it is: open files and set options inside it")
        }
        if options.mode != .normal && !(options.files.isEmpty && options.editorOptions.isEmpty) {
            throw Failure("--demo and --smoke use their own disposable files")
        }
        if let explicitDirectory {
            options.directory = explicitDirectory
        } else if options.files.count == 1, isDirectory(options.files[0]) {
            options.directory = options.files[0]
        } else if workingDirectory.hasPrefix("/") && workingDirectory != "/" {
            options.directory = standardized(workingDirectory)
        } else if let first = options.files.first {
            // Finder and the Dock start apps in /. Prefer the file's folder.
            options.directory = isDirectory(first) ? first : (first as NSString).deletingLastPathComponent
        }
        return options
    }

    private mutating func set(_ next: Mode) throws {
        guard mode == .normal || mode == next else { throw Failure("Choose only one of --demo and --smoke") }
        mode = next
    }

    private mutating func set(_ next: TabPolicy) throws {
        guard tabs == nil || tabs == next else {
            throw Failure("Choose only one of --tabs, --workspaces and --no-tabs")
        }
        tabs = next
    }

    /// The arguments that follow `nvim --embed`.
    package var neovimArguments: [String] {
        editorOptions + (files.isEmpty ? [] : ["--"] + files)
    }

    /// The tab chrome for this window, from the flag, the mode or preferences.
    package func tabPolicy(preference: TabPolicy) -> TabPolicy {
        switch mode {
        case .demo: .composed
        case .smoke, .verify: tabs ?? .tabs
        case .normal: tabs ?? preference
        }
    }

    /// A command line with the same meaning in any working directory.
    package var forwarded: [String] {
        var result: [String] = []
        // An attached Neovim keeps its own directory.
        if let directory, server == nil { result += ["--cwd", directory] }
        if let profile { result += ["--profile", profile] }
        if let server { result += ["--server", server] }
        switch tabs {
        case .tabs?: result.append("--tabs")
        case .workspaces?: result.append("--workspaces")
        case .composed?: result.append("--no-tabs")
        case nil: break
        }
        return result + editorOptions + (files.isEmpty ? [] : ["--"] + files)
    }

    /// Requests from Finder carry only file URLs.
    package static func opening(_ paths: [String], isDirectory: (String) -> Bool = directoryExists) -> LaunchOptions {
        var options = LaunchOptions()
        options.files = paths.map(standardized)
        if let first = options.files.first {
            options.directory = isDirectory(first) ? first : (first as NSString).deletingLastPathComponent
        }
        return options
    }

    /// The folder whose last session PicoVim may reopen: a normal launch on a
    /// folder (an argument or the terminal's working directory) with no files
    /// and no options for Neovim, such as -c or +cmd. nil otherwise.
    package var sessionFolder: String? {
        guard mode == .normal, profile == nil, server == nil, editorOptions.isEmpty, let directory,
            Self.directoryExists(directory)
        else { return nil }
        let folder = (directory as NSString).standardizingPath
        let only = files.map { ($0 as NSString).standardizingPath }
        guard only.isEmpty || only == [folder] else { return nil }
        return folder
    }

    package static func directoryExists(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    static func absolute(_ path: String, in directory: String) -> String {
        if path.hasPrefix("/") { return standardized(path) }
        let base = directory.hasPrefix("/") ? directory : "/"
        return standardized((base as NSString).appendingPathComponent(path))
    }

    /// Remove `.` and `..` without resolving symbolic links, which Neovim shows as typed.
    static func standardized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}

/// User settings. Environment variables and command-line flags win.
package struct Preferences: Equatable, Sendable {
    package enum CommandKeys: String, Sendable, CaseIterable {
        case mac, neovim
    }

    package enum OpenTarget: String, Sendable, CaseIterable {
        case newWindow, frontWindow
    }

    /// Empty selects the system monospaced font. `guifont` still wins.
    package var fontName = ""
    package var fontSize = 14.0
    package var tabs = TabPolicy.composed
    package var commandKeys = CommandKeys.mac
    /// Empty searches PATH and the usual install locations.
    package var neovimPath = ""
    package var shellEnvironment = true
    /// Read interactive startup files (`.zshrc`) too. Off is faster when
    /// PATH is set in login files such as `.zprofile`.
    package var shellInteractive = true
    package var openFiles = OpenTarget.newWindow
    package var quitWithLastWindow = true
    /// New windows join the front window as macOS window tabs.
    package var windowTabs = false
    /// Native surfaces the user keeps. Each one can be switched off, which
    /// removes its menu item and shortcut and leaves Neovim's own behaviour.
    package var nativeSurfaces = Set(NativeSurface.allCases).subtracting(NativeSurface.optIn)
    /// Show Neovim's own `vim.notify` as native notifications. Plugins such as
    /// nvim-notify and noice take precedence either way.
    package var nativeNotifications: Bool {
        get { nativeSurfaces.contains(.notifications) }
        set { if newValue { nativeSurfaces.insert(.notifications) } else { nativeSurfaces.remove(.notifications) } }
    }
    /// Holding a key repeats it, as Vim users expect (`jjjj`), instead of
    /// opening the macOS accent menu.
    package var holdToRepeat = true
    /// Regular, or a heavier or lighter face of the same family.
    package var fontWeight = FontWeight.regular
    /// Join sequences such as `->` and `!=` with the font's ligatures. Off,
    /// as in a terminal, because some people read code better without.
    package var ligatures = false
    /// Space between the grid and the window edge, in points.
    package var padding = 4.0
    /// 1 is opaque. Lower values show the desktop through default backgrounds.
    package var opacity = 1.0
    package var blur = true
    /// `#rrggbb` drawn when Neovim reports no background, as with
    /// transparent.nvim. Empty keeps black.
    package var background = ""
    package var cursorAnimation = true
    /// Ease scrolled text into place instead of jumping. Off by default.
    package var smoothScroll = false
    package var cursorParticles = ParticleMode.off
    /// A band of light across text as it is yanked.
    package var copyShine = true
    /// Experimental: attach new windows with `ext_multigrid`, so PicoVim
    /// composes Neovim's windows itself. `PICOVIM_MULTIGRID=1` or `0` overrides.
    package var multigrid = false
    /// Shadows under floating windows; they need `multigrid`.
    package var floatShadows = true
    /// Blur behind see-through floats; it needs `multigrid`.
    package var floatBlur = true
    /// Window animations; they need `multigrid`.
    package var windowAnimations = true
    package var cursorDuration = 0.12
    package var cursorTrail = 0.7
    /// Which Option keys send Meta (`<M-x>`) instead of composing special
    /// characters and dead keys.
    package var optionKey = OptionKey.off

    /// The Dock icon while PicoVim runs.
    package var iconColors = AppIcon.bundled.colors
    package var iconTheme = AppIcon.Theme.automatic

    package static let fontSizes = 6.0...96.0
    package static let paddings = 0.0...40.0
    package static let opacities = 0.3...1.0

    /// Matches Ghostty's `macos-option-as-alt`: one side can stay a text key.
    package enum OptionKey: String, Sendable, CaseIterable {
        case off, left, right, both

        /// Whether a press of Option on the given side sends Meta. A side
        /// macOS does not report counts as both.
        package func sendsMeta(left: Bool, right: Bool) -> Bool {
            let unknown = !left && !right
            switch self {
            case .off: return false
            case .both: return true
            case .left: return left || unknown
            case .right: return right || unknown
            }
        }
    }

    package enum FontWeight: String, Sendable, CaseIterable {
        case light, regular, medium, semibold, bold
    }

    /// Whether new windows use multigrid, with the environment's override.
    package func resolvedMultigrid(_ environment: [String: String]) -> Bool {
        switch environment["PICOVIM_MULTIGRID"] {
        case "1"?, "true"?, "yes"?: true
        case "0"?, "false"?, "no"?: false
        default: multigrid
        }
    }

    package var cursorMotion: CursorMotion {
        cursorAnimation ? CursorMotion(duration: cursorDuration, trail: cursorTrail) : .off
    }

    /// The background as RGB, if valid.
    package var backgroundRGB: Int? { Self.rgb(background) }

    package static func rgb(_ text: String) -> Int? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        return value
    }

    package init() {}

    package init(_ defaults: UserDefaults) {
        if let value = defaults.string(forKey: Stored.fontName) { fontName = value }
        let size = defaults.double(forKey: Stored.fontSize)
        if Self.fontSizes.contains(size) { fontSize = size }
        if let value = defaults.string(forKey: Stored.tabs).flatMap(TabPolicy.init) { tabs = value }
        if let value = defaults.string(forKey: Stored.commandKeys).flatMap(CommandKeys.init) { commandKeys = value }
        if let value = defaults.string(forKey: Stored.neovimPath) { neovimPath = value }
        if defaults.object(forKey: Stored.shellEnvironment) != nil {
            shellEnvironment = defaults.bool(forKey: Stored.shellEnvironment)
        }
        if let value = defaults.string(forKey: Stored.openFiles).flatMap(OpenTarget.init) { openFiles = value }
        if defaults.object(forKey: Stored.windowTabs) != nil { windowTabs = defaults.bool(forKey: Stored.windowTabs) }
        if defaults.object(forKey: Stored.quitWithLastWindow) != nil {
            quitWithLastWindow = defaults.bool(forKey: Stored.quitWithLastWindow)
        }
        if defaults.object(forKey: Stored.shellInteractive) != nil {
            shellInteractive = defaults.bool(forKey: Stored.shellInteractive)
        }
        if defaults.object(forKey: Stored.holdToRepeat) != nil {
            holdToRepeat = defaults.bool(forKey: Stored.holdToRepeat)
        }
        // Stored as the surfaces switched off, so a new surface starts on;
        // opt-in surfaces are stored as those switched on.
        if let off = defaults.stringArray(forKey: Stored.nativeSurfacesOff) {
            nativeSurfaces.subtract(off.compactMap(NativeSurface.init))
        }
        if let on = defaults.stringArray(forKey: Stored.nativeSurfacesOn) {
            nativeSurfaces.formUnion(on.compactMap(NativeSurface.init).filter(NativeSurface.optIn.contains))
        }
        if let value = defaults.string(forKey: Stored.fontWeight).flatMap(FontWeight.init) { fontWeight = value }
        if defaults.object(forKey: Stored.ligatures) != nil { ligatures = defaults.bool(forKey: Stored.ligatures) }
        func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
            guard defaults.object(forKey: key) != nil else { return nil }
            let value = defaults.double(forKey: key)
            return range.contains(value) ? value : nil
        }
        func flag(_ key: String) -> Bool? { defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key) }
        padding = number(Stored.padding, in: Self.paddings) ?? padding
        opacity = number(Stored.opacity, in: Self.opacities) ?? opacity
        blur = flag(Stored.blur) ?? blur
        if let value = defaults.string(forKey: Stored.background), value.isEmpty || Self.rgb(value) != nil {
            background = value
        }
        cursorAnimation = flag(Stored.cursorAnimation) ?? cursorAnimation
        smoothScroll = flag(Stored.smoothScroll) ?? smoothScroll
        multigrid = flag(Stored.multigrid) ?? multigrid
        floatShadows = flag(Stored.floatShadows) ?? floatShadows
        windowAnimations = flag(Stored.windowAnimations) ?? windowAnimations
        floatBlur = flag(Stored.floatBlur) ?? floatBlur
        copyShine = flag(Stored.copyShine) ?? copyShine
        if let value = defaults.string(forKey: Stored.cursorParticles).flatMap(ParticleMode.init) {
            cursorParticles = value
        }
        if let value = defaults.string(forKey: Stored.iconColors).flatMap(AppIcon.Colors.init) { iconColors = value }
        if let value = defaults.string(forKey: Stored.iconTheme).flatMap(AppIcon.Theme.init) { iconTheme = value }
        cursorDuration = number(Stored.cursorDuration, in: 0.01...1) ?? cursorDuration
        cursorTrail = number(Stored.cursorTrail, in: 0...1) ?? cursorTrail
        if let raw = defaults.string(forKey: Stored.optionKey), let value = OptionKey(rawValue: raw) {
            optionKey = value
        }
    }

    package func save(to defaults: UserDefaults) {
        defaults.set(fontName, forKey: Stored.fontName)
        defaults.set(fontSize, forKey: Stored.fontSize)
        defaults.set(tabs.rawValue, forKey: Stored.tabs)
        defaults.set(commandKeys.rawValue, forKey: Stored.commandKeys)
        defaults.set(neovimPath, forKey: Stored.neovimPath)
        defaults.set(shellEnvironment, forKey: Stored.shellEnvironment)
        defaults.set(openFiles.rawValue, forKey: Stored.openFiles)
        defaults.set(quitWithLastWindow, forKey: Stored.quitWithLastWindow)
        defaults.set(windowTabs, forKey: Stored.windowTabs)
        defaults.set(
            NativeSurface.allCases.filter { !nativeSurfaces.contains($0) && !NativeSurface.optIn.contains($0) }
                .map(\.rawValue),
            forKey: Stored.nativeSurfacesOff)
        defaults.set(
            NativeSurface.allCases.filter { nativeSurfaces.contains($0) && NativeSurface.optIn.contains($0) }
                .map(\.rawValue),
            forKey: Stored.nativeSurfacesOn)
        defaults.set(holdToRepeat, forKey: Stored.holdToRepeat)
        defaults.set(iconColors.rawValue, forKey: Stored.iconColors)
        defaults.set(iconTheme.rawValue, forKey: Stored.iconTheme)
        defaults.set(shellInteractive, forKey: Stored.shellInteractive)
        defaults.set(fontWeight.rawValue, forKey: Stored.fontWeight)
        defaults.set(ligatures, forKey: Stored.ligatures)
        defaults.set(padding, forKey: Stored.padding)
        defaults.set(opacity, forKey: Stored.opacity)
        defaults.set(blur, forKey: Stored.blur)
        defaults.set(background, forKey: Stored.background)
        defaults.set(cursorAnimation, forKey: Stored.cursorAnimation)
        defaults.set(smoothScroll, forKey: Stored.smoothScroll)
        defaults.set(multigrid, forKey: Stored.multigrid)
        defaults.set(floatShadows, forKey: Stored.floatShadows)
        defaults.set(windowAnimations, forKey: Stored.windowAnimations)
        defaults.set(floatBlur, forKey: Stored.floatBlur)
        defaults.set(copyShine, forKey: Stored.copyShine)
        defaults.set(cursorParticles.rawValue, forKey: Stored.cursorParticles)
        defaults.set(cursorDuration, forKey: Stored.cursorDuration)
        defaults.set(cursorTrail, forKey: Stored.cursorTrail)
        defaults.set(optionKey.rawValue, forKey: Stored.optionKey)
    }

    /// `PICOVIM_COMMAND_KEYS=neovim`, or `mac` (also `native`), overrides the setting.
    package func resolvedCommandKeys(_ environment: [String: String]) -> CommandKeys {
        switch environment["PICOVIM_COMMAND_KEYS"] {
        case "neovim": .neovim
        case "mac", "native": .mac
        default: commandKeys
        }
    }

    /// `PICOVIM_NVIM` takes priority, so the setting applies only without it.
    package func executable(_ environment: [String: String]) -> URL? {
        guard environment["PICOVIM_NVIM"] == nil, !neovimPath.isEmpty else { return nil }
        return URL(fileURLWithPath: neovimPath)
    }

    private enum Stored {
        static let fontName = "FontName"
        static let fontSize = "FontSize"
        static let tabs = "TabPolicy"
        static let commandKeys = "CommandKeys"
        static let neovimPath = "NeovimPath"
        static let shellEnvironment = "ShellEnvironment"
        static let openFiles = "OpenFiles"
        static let quitWithLastWindow = "QuitWithLastWindow"
        static let windowTabs = "WindowTabs"
        static let nativeSurfacesOff = "NativeSurfacesOff"
        static let nativeSurfacesOn = "NativeSurfacesOn"
        static let holdToRepeat = "HoldToRepeat"
        static let iconColors = "IconColors"
        static let iconTheme = "IconTheme"
        static let shellInteractive = "ShellInteractive"
        static let fontWeight = "FontWeight"
        static let ligatures = "Ligatures"
        static let padding = "Padding"
        static let opacity = "Opacity"
        static let blur = "Blur"
        static let background = "Background"
        static let cursorAnimation = "CursorAnimation"
        static let smoothScroll = "SmoothScroll"
        static let multigrid = "Multigrid"
        static let floatShadows = "FloatShadows"
        static let windowAnimations = "WindowAnimations"
        static let floatBlur = "FloatBlur"
        static let copyShine = "CopyShine"
        static let cursorParticles = "CursorParticles"
        static let cursorDuration = "CursorDuration"
        static let cursorTrail = "CursorTrail"
        static let optionKey = "OptionKey"
    }
}
