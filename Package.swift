// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Launcher",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Launcher",
            path: "Sources/Launcher",
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
