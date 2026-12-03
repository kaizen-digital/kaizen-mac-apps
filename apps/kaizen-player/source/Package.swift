// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KaizenPlayer",
    platforms: [.macOS("26.0")],
    targets: [
        .target(
            name: "KPCore",
            path: "Sources/KPCore",
            cSettings: [.unsafeFlags(["-I/opt/homebrew/include", "-O2", "-Wno-deprecated-declarations"])],
            linkerSettings: [
                .unsafeFlags(["-L/opt/homebrew/lib"]),
                .linkedLibrary("avformat"), .linkedLibrary("avcodec"), .linkedLibrary("avutil"),
                .linkedLibrary("swresample"), .linkedLibrary("swscale"),
                .linkedFramework("CoreVideo"), .linkedFramework("CoreFoundation"),
            ]
        ),
        .executableTarget(
            name: "KaizenPlayer",
            dependencies: ["KPCore"],
            path: "Sources/KaizenPlayer",
            linkerSettings: [
                .linkedFramework("AVFoundation"), .linkedFramework("AVKit"),
                .linkedFramework("MediaPlayer"), .linkedFramework("IOKit"),
            ]
        ),
    ]
)
