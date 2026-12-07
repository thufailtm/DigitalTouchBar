// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DigitalTouchBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "DigitalTouchBar", path: "Sources/DigitalTouchBar")
    ]
)
