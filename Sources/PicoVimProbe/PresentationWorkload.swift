import Foundation
import IsolatedNeovim
import PicoVimCore
import PicoVimPresentation

private struct Timing: Encodable {
    let medianMS: Double
    let p95MS: Double

    init(_ samples: [Double]) {
        let sorted = samples.sorted()
        let n = sorted.count
        medianMS = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
        p95MS = sorted[(n * 95 + 99) / 100 - 1]
    }
}

private struct PresentationSample: Encodable {
    let columns: Int
    let rows: Int
    let highlights: Int
    let completed: Int
    let resolvePalette: Timing
    let prepare: Timing
    let scrollToFlush: Timing
    let resizeToFlush: Timing
    let checksum: Int
}

// Exercise the same three passes as the native view, without any drawing.
// Read results into a reported checksum so release builds must do the work.
@inline(never)
private func prepare(_ frame: Frame, after previous: Screen?) throws -> (Screen, Int) {
    guard let screen = Screen(frame, replacing: previous) else { throw NeovimError.malformed("stale sample") }
    var result = screen.cursor?.background ?? 0
    for row in frame.rows.indices {
        screen.forEachRun(in: row) { result &+= $0.count &* $1.background }
        screen.forEachText(in: row) { result &+= $0.columns.count &* $0.style.foreground }
        screen.forEachRun(in: row) { columns, style in
            if style.underline != .none || style.strikethrough || style.overline {
                result &+= columns.count &* style.special
            }
        }
    }
    return (screen, result)
}

@inline(never)
private func resolve(_ frame: Frame) -> Palette { Palette(frame) }

private func sample(_ editor: NeovimSession, width: Int, height: Int, checkpoints: Bool) async throws {
    let initial = try await demoFrame(1, in: editor)
    var checksum = 0
    var palettes: [Double] = []
    for _ in 0..<100 {
        let start = ContinuousClock.now
        let palette = resolve(initial)
        palettes.append(milliseconds(start, .now))
        checksum &+= palette[initial.rows[0][0].highlight].foreground
    }

    var frames = editor.frames.makeAsyncIterator()
    var resizes: [Double] = []
    for i in 0..<20 {
        let columns = i.isMultiple(of: 2) ? width + 1 : width
        let start = ContinuousClock.now
        try await editor.resize(width: columns, height: height)
        while true {
            guard let frame = try await frames.next() else { throw NeovimError.closed }
            if frame.width == columns && frame.height == height { break }
        }
        resizes.append(milliseconds(start, .now))
    }

    try await editor.input("12Gzt")
    var previous: Screen?
    var scrolling: [Double] = []
    var preparation: [Double] = []
    for step in 0...200 {
        let expected = String(format: "local value_%03d ", step + 1)
        let start = ContinuousClock.now
        if step > 0 { try await editor.input("<C-e>") }
        let frame: Frame
        while true {
            guard let next = try await frames.next() else { throw NeovimError.closed }
            if next.rows[0].prefix(16).map(\.text).joined() == expected {
                frame = next
                break
            }
        }
        let arrived = ContinuousClock.now
        let (screen, value) = try prepare(frame, after: previous)
        let ready = ContinuousClock.now
        previous = screen
        checksum &+= value
        if step == 0 { continue }
        scrolling.append(milliseconds(start, arrived))
        preparation.append(milliseconds(arrived, ready))
        if step == 200 || (checkpoints && step == 10) {
            let result = PresentationSample(
                columns: width, rows: height, highlights: initial.highlights.count, completed: step,
                resolvePalette: Timing(palettes), prepare: Timing(preparation), scrollToFlush: Timing(scrolling),
                resizeToFlush: Timing(resizes), checksum: checksum)
            FileHandle.standardOutput.write(try JSONEncoder().encode(result) + Data([10]))
            if checkpoints { _ = readLine() }
        }
    }
}

func measurePresentation(checkpoints: Bool) async throws {
    for (width, height) in [(80, 24), (160, 50), (240, 80), (320, 100)] {
        let profile = try Profile.demo()
        defer { withExtendedLifetime(profile) {} }
        let editor = try await profile.launch(width: width, height: height)
        do {
            try await withTimeout(.seconds(120), "presentation workload") {
                try await sample(editor, width: width, height: height, checkpoints: checkpoints)
            }
            try await editor.shutdown()
        } catch {
            try? await editor.shutdown(discardChanges: true)
            throw error
        }
    }
}
