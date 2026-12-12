// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PicoVim",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PicoVimCore", targets: ["PicoVimCore"]),
        .executable(name: "picovim-probe", targets: ["PicoVimProbe"]),
    ],
    targets: [
        .systemLibrary(
            name: "CMsgpack",
            pkgConfig: "msgpack-c",
            providers: [.brew(["msgpack"])]
        ),
        .target(name: "PicoVimCore", dependencies: ["CMsgpack"]),
        .target(name: "PicoVimPresentation", dependencies: ["PicoVimCore"]),
        .target(name: "IsolatedNeovim", dependencies: ["PicoVimCore"], path: "Tests/Support"),
        .executableTarget(name: "PicoVimProbe", dependencies: ["PicoVimCore", "IsolatedNeovim"]),
        .testTarget(name: "PicoVimCoreTests", dependencies: ["PicoVimCore", "PicoVimPresentation", "IsolatedNeovim"]),
    ]
)
