// swift-tools-version: 5.9
import PackageDescription

// Keep in sync with the command name in ProbeOptions.swift.
let executableName = "plimsoll"

let package = Package(
    name: "ChargeLimiter",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ChargeCore", targets: ["ChargeCore"]),
        .library(name: "ChargeHardware", targets: ["ChargeHardware"]),
        .executable(name: executableName, targets: [executableName])
    ],
    targets: [
        .target(name: "ChargeCore"),
        .target(name: "ChargeHardware", dependencies: ["ChargeCore"]),
        .executableTarget(
            name: executableName,
            dependencies: ["ChargeCore", "ChargeHardware"]
        ),
        .testTarget(name: "ChargeCoreTests", dependencies: ["ChargeCore"]),
        .testTarget(name: "ChargeHardwareTests", dependencies: ["ChargeCore", "ChargeHardware"]),
        .testTarget(name: "PlimsollTests", dependencies: [.byName(name: executableName)])
    ],
    swiftLanguageVersions: [.v5]
)
