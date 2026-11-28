// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PPPCompanion",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PPPCompanion", targets: ["PPPCompanion"]),
    ],
    targets: [
        .target(name: "PPPCompanionCore"),
        .executableTarget(
            name: "PPPCompanion",
            dependencies: ["PPPCompanionCore"],
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("WebKit")]
        ),
        .executableTarget(
            name: "probe",
            dependencies: ["PPPCompanionCore"],
            exclude: ["Info.plist"],
            linkerSettings: [.linkedFramework("IOBluetooth")]
        ),
        .testTarget(name: "PPPCompanionCoreTests", dependencies: ["PPPCompanionCore"]),
    ]
)
