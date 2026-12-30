// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "kasetofon",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SoloistKit", targets: ["SoloistKit"]),
        .library(name: "PlayerCore", targets: ["PlayerCore"]),
    ],
    targets: [
        .target(name: "SoloistKit"),
        .target(name: "SpotifyWebAPI"),
        .target(name: "LyricsKit"),
        .target(name: "SpotifySession", dependencies: ["SpotifyWebAPI"]),
        .target(name: "PlayerCore", dependencies: ["SoloistKit"]),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "17e28312b8e18ab7cdbbe09a6fb28cc55a5479ec6c371dbc07cdecd2a14fd959"
        ),
        .executableTarget(
            name: "Kasetofon",
            dependencies: ["PlayerCore", "SoloistKit", "SpotifyWebAPI", "LyricsKit", "SpotifySession", "Sparkle"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .executableTarget(name: "kasetofon-probe", dependencies: ["SoloistKit", "SpotifyWebAPI", "SpotifySession"]),
        .testTarget(name: "SoloistKitTests", dependencies: ["SoloistKit"]),
        .testTarget(name: "SpotifyWebAPITests", dependencies: ["SpotifyWebAPI"]),
        .testTarget(name: "LyricsKitTests", dependencies: ["LyricsKit"]),
        .testTarget(name: "SpotifySessionTests", dependencies: ["SpotifySession", "SpotifyWebAPI"]),
        .testTarget(name: "PlayerCoreTests", dependencies: ["PlayerCore"]),
    ]
)
