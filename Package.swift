// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "KikiMic",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "KikiMic",
            path: "Sources/KikiMic",
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
    ]
)
