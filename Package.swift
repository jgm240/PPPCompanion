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
        .executableTarget(
            name: "probe",
            dependencies: ["MiPrinterCore"],
            exclude: ["Info.plist"],
            linkerSettings: [.linkedFramework("IOBluetooth")]
        ),
        .testTarget(name: "MiPrinterCoreTests", dependencies: ["MiPrinterCore"]),
    ]
)
