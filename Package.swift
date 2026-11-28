// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MiPrinter",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MiPrinter", targets: ["MiPrinter"]),
    ],
    targets: [
        .target(name: "MiPrinterCore"),
        .executableTarget(
            name: "MiPrinter",
            dependencies: ["MiPrinterCore"],
            linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("WebKit")]
        ),
        .testTarget(name: "MiPrinterCoreTests", dependencies: ["MiPrinterCore"]),
    ]
)
