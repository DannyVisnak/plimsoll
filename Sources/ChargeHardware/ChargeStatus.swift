import ChargeCore
import Foundation

package struct ChargeStatus {
    private static let limitNote = "The charge limit shown is the one macOS reports."
    private static let recalibrationNote =
        "Cause unknown. macOS sometimes charges to full to recalibrate its battery reading."

    private let battery: BatterySnapshot?
    package let sample: OvershootTracker.Sample

    init(battery: BatterySnapshot?, reading: BatteryLimitReading) {
        self.battery = battery
        let limit = reading.effectiveLimit
        let state: HoldAssessment = reading == .unreadable ? .unknown(reason: .limitUnavailable) :
            HoldAssessment.assess(
                percent: battery?.percent, limit: limit,
                externalPower: battery?.externalPowerConnected, isCharging: battery?.isCharging
            )
        sample = OvershootTracker.Sample(
            timestamp: battery?.timestamp ?? Date(), state: state, percent: battery?.percent, limit: limit
        )
    }

    package static func read() -> ChargeStatus {
        ChargeStatus(battery: BatteryReader().read(), reading: readLimit())
    }

    package static func render(
        json: Bool, nativeLimit: PropertyValue? = nil, conflictingApps: [String]? = nil
    ) throws -> Data {
        let properties = BatteryReader().registryProperties()
        let status = ChargeStatus(
            battery: BatteryReader.snapshot(from: properties, timestamp: Date()), reading: readLimit()
        )
        if json {
            let redactor = ProbeEnvironment.redactor(profile: [:], battery: properties ?? [:])
            return try status.json(
                redactor: redactor, properties: properties ?? [:], nativeLimit: nativeLimit,
                machine: ProbeEnvironment.machine(profile: [:]), conflictingApps: conflictingApps
            )
        }
        return Data(status.text.utf8)
    }

    private static func readLimit() -> BatteryLimitReading {
        let output = ReadOnlyProcess.run("/usr/bin/pmset", ["-g", "battlimit"])
        guard output.exitCode == 0 else { return .unreadable }
        return BatteryLimitReading.parse(output.stdout)
    }

    package var stateLine: String {
        switch sample.state {
        case .noLimitSet: return "No charge limit"
        case .onBattery: return "On battery"
        case .chargingTowardLimit: return "Charging to \(Self.limitLabel(sample.limit))"
        case .holdingAtLimit: return "Holding at \(Self.limitLabel(sample.limit))"
        case .aboveLimitNotCharging, .chargingPastLimit:
            return "Above your limit: \(percentLine)"
        case .belowHoldNotCharging:
            return "Plugged in, below the charge limit and not charging"
        case .unknown(reason: .limitUnavailable), .unknown(reason: .invalidLimit):
            return "Charge limit unavailable"
        case .unknown:
            return "Waiting for battery data"
        }
    }

    package var powerLine: String {
        guard let battery = battery else { return "Unavailable" }
        guard battery.externalPowerConnected else { return "On battery" }

        var parts: [String] = ["Plugged in"]
        if let watts = battery.adapterWatts { parts.append("\(watts) W adapter") }
        parts.append(battery.isCharging ? "charging" : "not charging")
        return parts.joined(separator: ", ")
    }

    var text: String {
        var lines: [String] = [
            stateLine, "",
            "  Battery       \(percentLine)",
            "  Limit         \(limitLine)",
            "  Power         \(powerLine)",
            "  Note          \(Self.limitNote)"
        ]
        if sample.state == .chargingPastLimit { lines.append("                \(Self.recalibrationNote)") }
        return lines.joined(separator: "\n") + "\n"
    }

    func json(
        redactor: Redactor, properties: [String: Any] = [:], nativeLimit: PropertyValue? = nil,
        machine: MachineInfo? = nil, conflictingApps: [String]? = nil
    ) throws -> Data {
        let state: (name: String, reason: HoldAssessment.UnknownReason?)
        switch sample.state {
        case .noLimitSet: state = ("noLimitSet", nil)
        case .onBattery: state = ("onBattery", nil)
        case .chargingTowardLimit: state = ("chargingTowardLimit", nil)
        case .holdingAtLimit: state = ("holdingAtLimit", nil)
        case .aboveLimitNotCharging: state = ("aboveLimitNotCharging", nil)
        case .chargingPastLimit: state = ("chargingPastLimit", nil)
        case .belowHoldNotCharging: state = ("belowHoldNotCharging", nil)
        case .unknown(let reason): state = ("unknown", reason)
        }

        let source: String = battery.map { $0.externalPowerConnected ? "external" : "battery" } ?? "unknown"
        var fields: [String: PropertyValue] = [
            "percent": sample.percent.map { PropertyValue.integer(Int64($0)) } ?? .null,
            "limit": sample.limit.map { PropertyValue.integer(Int64($0)) } ?? .null,
            "powerSource": .string(source),
            "isCharging": battery.map { PropertyValue.bool($0.isCharging) } ?? .null,
            "state": .string(state.name),
            "stateLine": .string(stateLine),
            "note": .string(Self.limitNote)
        ]
        let telemetry = [
            "displayedPercent": BatteryReader.displayedPercent(from: properties),
            "hardwarePercent": BatteryReader.hardwarePercent(from: properties),
            "adapterWatts": battery?.adapterWatts,
            "cycleCount": battery?.cycleCount,
            "designCapacity": battery?.designCapacity,
            "maxCapacity": battery?.maxCapacity
        ]
        for (key, value) in telemetry {
            if let value = value { fields[key] = .integer(Int64(value)) }
        }
        if let temperature = battery?.temperatureCelsius { fields["temperatureCelsius"] = .number(temperature) }
        if let nativeLimit = nativeLimit { fields["native"] = nativeLimit }
        if let model = machine?.modelIdentifier { fields["modelIdentifier"] = .string(model) }
        if let version = machine?.macOSVersion { fields["macOSVersion"] = .string(version) }
        if let build = machine?.macOSBuild { fields["macOSBuild"] = .string(build) }
        if let apps = conflictingApps { fields["conflictingApps"] = .array(apps.map(PropertyValue.string)) }
        if let reason = state.reason { fields["unknownReason"] = .string(reason.rawValue) }
        if sample.state == .chargingPastLimit { fields["detail"] = .string(Self.recalibrationNote) }
        return try ReportRendering.jsonLine(fields, redactor: redactor)
    }

    private var percentLine: String {
        sample.percent.map { "\($0)%" } ?? "Unavailable"
    }

    private var limitLine: String {
        if let limit = sample.limit {
            return limit == 100 ? "100% (no limit)" : "\(limit)%, confirmed by macOS"
        }
        return sample.state == .unknown(reason: .limitUnavailable) ? "Unavailable" : "No charge limit"
    }

    package static func limitLabel(_ limit: Int?) -> String {
        limit.map { "\($0)%" } ?? "no charge limit"
    }
}
