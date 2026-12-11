import Foundation

public struct AppStatus: Sendable {
    private struct Payload: Decodable, Sendable {
        let percent: Int?
        let displayedPercent: Int?
        let hardwarePercent: Int?
        let limit: Int?
        let powerSource: String
        let isCharging: Bool?
        let state: String
        let stateLine: String
        let detail: String?
        let adapterWatts: Int?
        let temperatureCelsius: Double?
        let cycleCount: Int?
        let designCapacity: Int?
        let maxCapacity: Int?
        let modelIdentifier: String?
        let macOSVersion: String?
        let macOSBuild: String?
        let conflictingApps: [String]?
        let native: NativeCapability?
    }

    public struct NativeCapability: Decodable, Sendable {
        public let state: String
        let settableLimits: [Int]
        public let originalLimit: Int?
        public let ownedLimit: Int?
        public let currentLimit: Int?
        public let hasRecoveryRecord: Bool
        let canRestore: Bool
        let revision: String?
    }

    private let payload: Payload
    public let sampledAt: Date

    public init(data: Data, sampledAt: Date) throws {
        payload = try JSONDecoder().decode(Payload.self, from: data)
        self.sampledAt = sampledAt
    }

    public var batteryPercent: Int? { Self.validPercent(payload.percent) }
    public var displayedPercent: Int? { Self.validPercent(payload.displayedPercent) }
    public var hardwarePercent: Int? { Self.validPercent(payload.hardwarePercent) }
    public var limit: Int? { Self.validPercent(payload.limit) }
    public var chargeLimitBelowFull: Int? {
        guard let value = native?.currentLimit ?? limit, (1..<100).contains(value) else { return nil }
        return value
    }
    public var externalPower: Bool { payload.powerSource == "external" }
    var onBatteryPower: Bool { payload.powerSource == "battery" }
    public var charging: Bool? { payload.isCharging }
    public var state: String { payload.state }
    public var stateLine: String { payload.stateLine }
    public var detail: String? { payload.detail }
    public var adapterWatts: Int? { payload.adapterWatts }
    public var temperatureCelsius: Double? { payload.temperatureCelsius }
    public var cycleCount: Int? { payload.cycleCount }
    public var modelIdentifier: String? { payload.modelIdentifier }
    public var macOSVersion: String? { payload.macOSVersion }
    public var macOSBuild: String? { payload.macOSBuild }
    public var conflictingApps: [String] { payload.conflictingApps ?? [] }
    public var native: NativeCapability? { payload.native }

    public var healthPercent: Int? {
        guard let design = payload.designCapacity, design > 0,
              let maximum = payload.maxCapacity, maximum >= 0 else { return nil }
        let percent = 100 * Double(maximum) / Double(design)
        return Int(exactly: percent.rounded())
    }

    public func settableLimits(at now: Date) -> [Int] {
        guard isFresh(at: now), externalPower, let native, native.state == "ready",
              let current = native.currentLimit, Self.isAppleLimit(current) else { return [] }
        let supported = Set(native.settableLimits.filter(Self.isAppleLimit))
        guard supported.contains(current) else { return [] }
        return supported.sorted()
    }

    public enum ChargeLimitAvailability: Equatable, Sendable {
        case available, unavailable, unknown
    }

    public func chargeLimitAvailability(_ percent: Int, at now: Date) -> ChargeLimitAvailability {
        guard isFresh(at: now), let native else { return .unknown }
        if native.state == "unsupported" { return .unavailable }
        return settableLimits(at: now).contains(percent) ? .available : .unknown
    }

    public struct RestoreConfirmation: Equatable, Sendable {
        public let originalLimit: Int
        public let revision: UUID
    }

    public enum RemovalConfirmation: Equatable, Sendable {
        case settingsOnly
        case restore(RestoreConfirmation)

        public var originalLimit: Int? {
            if case .restore(let confirmation) = self { return confirmation.originalLimit }
            return nil
        }
    }

    public func canRestore(at now: Date) -> Bool { restoreConfirmation(at: now) != nil }

    public func restoreConfirmation(at now: Date) -> RestoreConfirmation? {
        guard isFresh(at: now), externalPower, let native,
              native.state == "ready" || native.state == "recoveryRequired",
              native.hasRecoveryRecord, native.canRestore,
              let original = native.originalLimit, Self.isAppleLimit(original),
              let value = native.revision, let revision = UUID(uuidString: value) else { return nil }
        return RestoreConfirmation(originalLimit: original, revision: revision)
    }

    public func removalConfirmation(at now: Date) -> RemovalConfirmation? {
        let age = now.timeIntervalSince(sampledAt)
        guard (0...30).contains(age), let native else { return nil }
        if native.hasRecoveryRecord { return restoreConfirmation(at: now).map(RemovalConfirmation.restore) }
        guard native.revision == nil, native.originalLimit == nil, native.ownedLimit == nil,
              ["ready", "unplugged", "unavailable", "unsupported", "conflict"].contains(native.state) else { return nil }
        return .settingsOnly
    }

    public func isFresh(at now: Date) -> Bool {
        let age = now.timeIntervalSince(sampledAt)
        return (0...30).contains(age) && batteryPercent != nil && charging != nil
    }

    static func isAppleLimit(_ value: Int) -> Bool {
        (80...100).contains(value) && value.isMultiple(of: 5)
    }

    static func validPercent(_ value: Int?) -> Int? {
        guard let value, (0...100).contains(value) else { return nil }
        return value
    }
}

public struct AppCommandResult: Decodable, Sendable {
    public enum RestoreOutcome: Equatable, Sendable {
        case restored(Int)
        case unconfirmed
    }

    public let result: String
    public let currentLimit: Int?

    public func confirmsSet(_ requested: Int) -> Bool {
        (result == "applied" || result == "unchanged") && currentLimit == requested
    }

    public func confirmsRestore(original: Int, status: AppStatus?) -> Bool {
        guard let status, status.native?.hasRecoveryRecord == false else { return false }
        return restoreOutcome(original: original) == .restored(original) && status.native?.currentLimit == original
    }

    public func restoreOutcome(original: Int) -> RestoreOutcome {
        guard let current = AppStatus.validPercent(currentLimit) else { return .unconfirmed }
        switch result {
        case "restored" where current == original: return .restored(current)
        default: return .unconfirmed
        }
    }
}
