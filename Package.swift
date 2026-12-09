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
        .library(name: "ChargeLab", targets: ["ChargeLab"]),
        .executable(name: executableName, targets: [executableName]),
        .executable(name: "plimsoll-lab", targets: ["plimsoll-lab"])
    ],
    targets: [
        .target(name: "ChargeCore"),
        .target(name: "ChargeHardware", dependencies: ["ChargeCore"]),
        .target(name: "ChargeLab"),
        .executableTarget(
            name: executableName,
            dependencies: ["ChargeCore", "ChargeHardware"]
        ),
        .executableTarget(
            name: "plimsoll-lab",
            dependencies: ["ChargeCore", "ChargeHardware", "ChargeLab"]
        ),
        .testTarget(name: "ChargeCoreTests", dependencies: ["ChargeCore"]),
        .testTarget(name: "ChargeHardwareTests", dependencies: ["ChargeCore", "ChargeHardware"]),
        .testTarget(name: "ChargeLabTests", dependencies: ["ChargeLab"]),
        .testTarget(name: "PlimsollTests", dependencies: [.byName(name: executableName)])
    ],
    swiftLanguageVersions: [.v5]
)
