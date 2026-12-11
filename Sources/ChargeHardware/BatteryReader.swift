import ChargeCore
import CoreFoundation
import Darwin
import Foundation
import IOKit

public struct BatteryReader {
    public init() {}

    public func read() -> BatterySnapshot? {
        Self.snapshot(from: registryProperties(), timestamp: Date())
    }

    package func registryProperties() -> [String: Any]? {
        Self.registryProperties(matching: "AppleSmartBattery")
    }

    static func registryProperties(matching name: String) -> [String: Any]? {
        guard let matching = IOServiceMatching(name) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { _ = IOObjectRelease(service) }

        // VERIFY-ON-MAC: Check the imported CF out parameter signature and the retained dictionary bridge.
        var properties: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS, let dictionary: CFMutableDictionary = properties?.takeRetainedValue() else {
            return nil
        }
        let mutableBridge: NSMutableDictionary = dictionary as NSMutableDictionary
        let bridged: NSDictionary = mutableBridge as NSDictionary
        return bridged as? [String: Any]
    }

    static func snapshot(from properties: [String: Any]?, timestamp: Date) -> BatterySnapshot? {
        guard let properties = properties,
              let percent = capacityPercent(from: properties) else {
            return nil
        }

        let adapter = properties["AdapterDetails"] as? [String: Any]
        // VERIFY-ON-MAC: Confirm centidegrees Celsius on Apple silicon.
        let temperature = integer(properties["Temperature"]).map { Double($0) / 100 }

        return BatterySnapshot(
            percent: percent,
            isCharging: (properties["IsCharging"] as? NSNumber)?.boolValue ?? false,
            externalPowerConnected: (properties["ExternalConnected"] as? NSNumber)?.boolValue ?? false,
            temperatureCelsius: temperature,
            cycleCount: integer(properties["CycleCount"]),
            designCapacity: integer(properties["DesignCapacity"]),
            maxCapacity: integer(properties["AppleRawMaxCapacity"]),
            adapterWatts: integer(adapter?["Watts"]),
            timestamp: timestamp
        )
    }

    static func displayedPercent(from properties: [String: Any]) -> Int? {
        guard integer(properties["MaxCapacity"]) == 100,
              let current = integer(properties["CurrentCapacity"]), (0...100).contains(current) else { return nil }
        return current
    }

    static func hardwarePercent(from properties: [String: Any]) -> Int? {
        guard let current = integer(properties["AppleRawCurrentCapacity"]), current >= 0,
              let maximum = integer(properties["AppleRawMaxCapacity"]), maximum > 0 else { return nil }
        return percentage(current: current, maximum: maximum)
    }

    package static func capacityPercent(from properties: [String: Any]) -> Int? {
        // VERIFY-ON-MAC: Confirm the paired raw and relative capacity readings on Apple silicon.
        if let percent = hardwarePercent(from: properties) { return percent }
        guard let current = integer(properties["CurrentCapacity"]), current >= 0 else { return nil }
        if current > 100, let maximum = integer(properties["AppleRawMaxCapacity"]), maximum > 0 {
            return percentage(current: current, maximum: maximum)
        }
        if let maximum = integer(properties["MaxCapacity"]), maximum > 0 {
            return percentage(current: current, maximum: maximum)
        }
        guard current <= 100 else { return nil }
        return current
    }

    private static func percentage(current: Int, maximum: Int) -> Int {
        let fraction = Double(min(current, maximum)) / Double(maximum)
        return Int((fraction * 100).rounded())
    }

    static func selectedProperties(from properties: [String: Any]) -> [String: Any] {
        let keys = [
            "CurrentCapacity", "MaxCapacity", "DesignCapacity", "CycleCount", "Temperature",
            "IsCharging", "ExternalConnected", "FullyCharged"
        ]
        var selected: [String: Any] = [:]
        for key in keys {
            selected[key] = properties[key]
        }

        for (outer, inner) in [("AdapterDetails", "Watts"), ("ChargerData", "NotChargingReason")] {
            if let nested = properties[outer] as? [String: Any], let value = nested[inner] {
                selected[outer] = [inner: value]
            }
        }
        return selected
    }

    private static func integer(_ value: Any?) -> Int? {
        value as? Int
    }
}
