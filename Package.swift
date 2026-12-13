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
        .target(
            name: "IsolatedNeovim", dependencies: ["PicoVimCore"],
            resources: [.copy("Demo.lua"), .copy("Smoke.lua")]),
        .executableTarget(
            name: "PicoVimProbe", dependencies: ["PicoVimCore", "PicoVimPresentation", "IsolatedNeovim"]),
        .testTarget(name: "PicoVimCoreTests", dependencies: ["PicoVimCore", "PicoVimPresentation", "IsolatedNeovim"]),
    ]
)

#if os(macOS)
    package.products.append(.executable(name: "picovim", targets: ["PicoVimApp"]))
    package.targets += [
        .target(name: "PicoVimMac", dependencies: ["PicoVimCore", "PicoVimPresentation"]),
        .executableTarget(
            name: "PicoVimApp", dependencies: ["PicoVimCore", "PicoVimPresentation", "PicoVimMac", "IsolatedNeovim"]),
        .testTarget(
            name: "PicoVimMacTests",
            dependencies: ["PicoVimCore", "PicoVimPresentation", "PicoVimMac", "IsolatedNeovim"]),
    ]
#endif
