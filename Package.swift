// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PomodoroBar",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PomodoroCore", targets: ["PomodoroCore"]),
        .executable(name: "PomodoroBar", targets: ["PomodoroBar"]),
    ],
    targets: [
        .target(
            name: "PomodoroCore",
            path: "Sources/PomodoroCore"
        ),
        .executableTarget(
            name: "PomodoroBar",
            dependencies: ["PomodoroCore"],
            path: "Sources/PomodoroBar"
        ),
        .testTarget(
            name: "PomodoroCoreTests",
            dependencies: ["PomodoroCore"],
            path: "Tests/PomodoroCoreTests"
        ),
    ]
)
