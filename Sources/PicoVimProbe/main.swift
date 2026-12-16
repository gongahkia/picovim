import Foundation
import IsolatedNeovim
import PicoVimCore

private struct Sample: Encodable {
    let version: String
    let firstFlushMS: Double
    let inputAcceptedMS: Double
    let keyToFlushMS: Double
}

func milliseconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: end).components
    return Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--demo"] {
        try await runDemo()
        exit(0)
    }
    if arguments == ["--presentation"] || arguments == ["--presentation", "--sample"] {
        try await measurePresentation(checkpoints: arguments.contains("--sample"))
        exit(0)
    }
    if arguments.first == "--search", arguments.count <= 2 {
        let directory = arguments.count == 2 ? arguments[1] : FileManager.default.currentDirectoryPath
        await measureSearch(in: URL(fileURLWithPath: directory))
        exit(0)
    }
    if arguments.first == "--heavy", arguments.count >= 2 {
        let runs = arguments.count >= 3 ? max(1, Int(arguments[2]) ?? 3) : 3
        try await measureHeavy(pluginRoot: arguments[1], runs: runs)
        exit(0)
    }
    if arguments == ["--interaction"] || arguments == ["--interaction", "--sample"] {
        try await measureInteraction(checkpoints: arguments.contains("--sample"))
        exit(0)
    }
    guard arguments.isEmpty || arguments == ["--sample"] || arguments == ["--scroll"] else {
        throw NeovimError.transport(
            "usage: picovim-probe [--demo | --sample | --scroll | --presentation | --interaction | --search [dir] | --heavy plugin-root [runs]]"
        )
    }
    let sampling = !arguments.isEmpty
    let scroll = arguments == ["--scroll"]
    let config = scroll ? "vim.o.wrap = false" : "vim.keymap.set('n', '<F6>', 'iPicoVim via init.lua<Esc>')"
    try await withProfile(config: config) { profile in
        let start = ContinuousClock.now
        let editor = try await profile.launch()
        do {
            if scroll {
                try await measureScrolling(in: profile, editor: editor)
                try await editor.shutdown()
                return
            }
            let initial = try await nextMatch(in: editor.frames, "first flush")
            let ready = ContinuousClock.now
            try await editor.input("<F6>")
            let accepted = ContinuousClock.now
            let edited = try await nextMatch(in: editor.frames, "mapped input") { frame in
                frame.rows[0].map(\.text).joined().hasPrefix("PicoVim via init.lua")
            }
            let flushed = ContinuousClock.now
            let state = try await editor.state()
            guard let cursor = edited.cursor else { throw NeovimError.malformed("missing cursor") }
            let api = editor.capabilities
            let sample = Sample(
                version: api.version, firstFlushMS: milliseconds(start, ready),
                inputAcceptedMS: milliseconds(start, accepted), keyToFlushMS: milliseconds(ready, flushed))
            if sampling {
                // Keep the process tree alive until the external sampler closes stdin.
                FileHandle.standardOutput.write(try JSONEncoder().encode(sample) + Data([10]))
                _ = readLine()
            } else {
                print("Neovim \(api.version) · API \(api.apiLevel) · channel \(api.channel) · ext_linegrid")
                print(
                    "\(initial.width)×\(initial.height) · frame \(edited.sequence) · cursor (\(cursor.row), \(cursor.column))"
                )
                let windows = state.tabpages.flatMap(\.windows).count
                print(
                    "\(state.listedBuffers.count) listed buffer(s) · \(windows) window(s) · \(state.tabpages.count) tabpage(s)"
                )
                print(edited.rows[0].map(\.text).joined().trimmingCharacters(in: .whitespaces))
                print(
                    "Launch to first flush \(sample.firstFlushMS) ms · key to matching flush \(sample.keyToFlushMS) ms")
            }
        } catch {
            try? await editor.discardFixture()
            throw error
        }
        try await editor.discardFixture()
    }
    if !sampling { print("Neovim exited cleanly.") }
} catch {
    FileHandle.standardError.write(Data("picovim-probe: \(error)\n".utf8))
    exit(1)
}
