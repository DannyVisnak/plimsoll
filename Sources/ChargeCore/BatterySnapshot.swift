import Foundation

public struct BatterySnapshot: Codable, Equatable {
    public let percent: Int
    public let isCharging: Bool
    public let externalPowerConnected: Bool
    public let temperatureCelsius: Double?
    public let cycleCount: Int?
    public let designCapacity: Int?
    /// AppleRawMaxCapacity as reported by the battery registry, when available.
    public let maxCapacity: Int?
    public let adapterWatts: Int?
    public let timestamp: Date

    public init(
        percent: Int,
        isCharging: Bool,
        externalPowerConnected: Bool,
        temperatureCelsius: Double? = nil,
        cycleCount: Int? = nil,
        designCapacity: Int? = nil,
        maxCapacity: Int? = nil,
        adapterWatts: Int? = nil,
        timestamp: Date
    ) {
        self.percent = min(100, max(0, percent))
        self.isCharging = isCharging
        self.externalPowerConnected = externalPowerConnected
        self.temperatureCelsius = temperatureCelsius
        self.cycleCount = cycleCount
        self.designCapacity = designCapacity
        self.maxCapacity = maxCapacity
        self.adapterWatts = adapterWatts
        self.timestamp = timestamp
    }

    private enum CodingKeys: String, CodingKey {
        case percent, isCharging, externalPowerConnected, temperatureCelsius
        case cycleCount, designCapacity, maxCapacity, adapterWatts, timestamp
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let percent = try values.decode(Int.self, forKey: .percent)
        guard (0...100).contains(percent) else {
            throw DecodingError.dataCorruptedError(
                forKey: .percent, in: values, debugDescription: "Battery percentage must be in 0...100."
            )
        }

        self.init(
            percent: percent,
            isCharging: try values.decode(Bool.self, forKey: .isCharging),
            externalPowerConnected: try values.decode(Bool.self, forKey: .externalPowerConnected),
            temperatureCelsius: try values.decodeIfPresent(Double.self, forKey: .temperatureCelsius),
            cycleCount: try values.decodeIfPresent(Int.self, forKey: .cycleCount),
            designCapacity: try values.decodeIfPresent(Int.self, forKey: .designCapacity),
            maxCapacity: try values.decodeIfPresent(Int.self, forKey: .maxCapacity),
            adapterWatts: try values.decodeIfPresent(Int.self, forKey: .adapterWatts),
            timestamp: try values.decode(Date.self, forKey: .timestamp)
        )
    }
}
