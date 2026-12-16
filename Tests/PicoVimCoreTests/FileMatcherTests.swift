import Foundation
import PicoVimPresentation
import Testing

struct FileMatcherTests {
    private let paths = [
        "README.md", "Sources/PicoVimApp/Application.swift", "Sources/PicoVimApp/FindBar.swift",
        "Sources/PicoVimCore/Find.swift", "Tests/PicoVimCoreTests/FindTests.swift", "docs/find-notes.md",
        "Sources/PicoVimPresentation/FileMatcher.swift",
    ]

    @Test func fileNamesBeatPathsAndRunsBeatScatter() {
        let matcher = FileMatcher(paths: paths)
        #expect(
            matcher.best("find").prefix(2) == ["Sources/PicoVimCore/Find.swift", "Sources/PicoVimApp/FindBar.swift"])
        #expect(matcher.best("fbar").first == "Sources/PicoVimApp/FindBar.swift")
        #expect(matcher.best("app/app").first == "Sources/PicoVimApp/Application.swift")
        #expect(matcher.best("FILEMATCH").first == "Sources/PicoVimPresentation/FileMatcher.swift")
        #expect(matcher.best("zzz").isEmpty)
    }

    @Test func recentFilesComeFirstAndShowWithoutAQuery() {
        let matcher = FileMatcher(paths: paths, recent: ["Tests/PicoVimCoreTests/FindTests.swift", "new.lua"])
        #expect(matcher.best("", limit: 3) == ["Tests/PicoVimCoreTests/FindTests.swift", "new.lua", "README.md"])
        #expect(matcher.best("findtests").first == "Tests/PicoVimCoreTests/FindTests.swift")
        #expect(matcher.best("new").first == "new.lua")
    }

    @Test func aHundredThousandPathsFilterQuickly() {
        var many: [String] = []
        for a in 0..<100 {
            for b in 0..<1000 { many.append("src/module\(a)/component_\(b)/file\(b % 37).swift") }
        }
        let start = ContinuousClock.now
        let matcher = FileMatcher(paths: many)
        let built = ContinuousClock.now
        let found = matcher.best("mod42comp7file")
        let done = ContinuousClock.now
        #expect(found.first?.hasPrefix("src/module42/component_7") == true)
        // Only catches a pathological regression: debug builds run beside
        // other tests. `picovim-probe --search` measures the release build.
        #expect(built - start < .seconds(20))
        #expect(done - built < .seconds(10))
        print("FileMatcher 100k: index \(built - start), query \(done - built)")
    }
}
