import Foundation
import PicoVimCore
import PicoVimPresentation

/// Go to File and Find in Files without the UI: index and query 100,000
/// synthetic paths, then list and search a real directory.
func measureSearch(in directory: URL) async {
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    func p95(_ values: [Double]) -> Double {
        values.sorted()[min(values.count - 1, Int((Double(values.count) * 0.95).rounded(.up)) - 1)]
    }
    var paths: [String] = []
    paths.reserveCapacity(100_000)
    for a in 0..<100 {
        for b in 0..<1000 { paths.append("src/module\(a)/component_\(b)/file\(b % 37).swift") }
    }
    var builds: [Double] = []
    var matcher = FileMatcher(paths: [])
    for _ in 0..<5 {
        let start = ContinuousClock.now
        matcher = FileMatcher(paths: paths, recent: Array(paths.prefix(200)))
        builds.append(milliseconds(start, .now))
    }
    let queries = ["m", "mod", "mod42", "mod42comp7", "mod42comp7file", "zzzz", "component_999/file", "f.swift"]
    var timings: [Double] = []
    var found = 0
    for _ in 0..<5 {
        for query in queries {
            let start = ContinuousClock.now
            found &+= matcher.best(query, limit: 200).count
            timings.append(milliseconds(start, .now))
        }
    }
    print(
        String(
            format:
                "FileMatcher 100,000 paths: build %.1f ms median · query %.2f / %.2f ms median / p95 over %d queries (%d)",
            median(builds), median(timings), p95(timings), timings.count, found))

    var lists: [Double] = []
    var index = FileIndex()
    for _ in 0..<5 {
        let start = ContinuousClock.now
        index = await FileIndex.list(directory)
        lists.append(milliseconds(start, .now))
    }
    print(
        String(
            format: "FileIndex %@: %d files via %@ in %.1f ms median", directory.lastPathComponent, index.paths.count,
            index.source, median(lists)))

    for text in ["func", "NeovimSession", "zzzz_never_present"] {
        var runs: [Double] = []
        var result = WorkspaceSearch()
        for _ in 0..<5 {
            let start = ContinuousClock.now
            result = await WorkspaceSearch.run(.init(text, caseSensitive: true), in: directory)
            runs.append(milliseconds(start, .now))
        }
        print(
            String(
                format: "Search %@: %d%@ matches via %@ in %.1f ms median", text, result.matches.count,
                result.truncated ? "+" : "", result.tool, median(runs)))
    }
}
