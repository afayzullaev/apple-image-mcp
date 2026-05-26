// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "imagegen",
    platforms: [
        // ImagePlayground framework appeared in macOS 15.1. The headless
        // `ImageCreator` API requires 15.4 and is gated with `if #available`
        // at runtime so the binary can still launch on 15.1 and print a
        // useful error instead of crashing on a missing symbol.
        .macOS("15.1")
    ],
    targets: [
        .executableTarget(
            name: "imagegen",
            path: "Sources/imagegen",
            exclude: ["Info.plist"],
            linkerSettings: [
                // Embed Info.plist directly into the Mach-O binary's
                // __TEXT,__info_plist section. macOS reads LSUIElement
                // from there for command-line tools, so the process
                // behaves as an "agent" with no Dock icon and no menu bar.
                // Without this, ImagePlayground's XPC services that expect
                // a UI-capable host can refuse to serve a faceless CLI.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/imagegen/Info.plist",
                ])
            ]
        )
    ]
)
