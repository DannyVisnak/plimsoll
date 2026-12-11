import Foundation

public enum SMCKey: String, CaseIterable, Hashable {
    case ch0b = "CH0B"
    case ch0c = "CH0C"
}

public enum SMCByte: UInt8 {
    case release = 0x00
    case inhibit = 0x02
}

public struct SMCKeyReading {
    public let size: UInt32
    public let type: String
    public let bytes: [UInt8]?
    public let readError: String?

    public init(size: UInt32, type: String, bytes: [UInt8]?, readError: String? = nil) {
        self.size = size
        self.type = type
        self.bytes = bytes
        self.readError = readError
    }
}

public protocol SMCBackend {
    func read(_ key: SMCKey) throws -> SMCKeyReading?
    func write(_ key: SMCKey, value: SMCByte) throws
}

public enum SMCHoldError: LocalizedError {
    case invalidWrite
    case missingKey(SMCKey)
    case wrongSize(SMCKey, UInt32)
    case readback(SMCKey, expected: SMCByte, actual: String)
    case externalPowerRequired
    case chargingBaselineRequired

    public var errorDescription: String? {
        switch self {
        case .invalidWrite: return "Refused an SMC write outside the lab key, size or byte allow-list."
        case .missingKey(let key): return "\(key.rawValue) is missing."
        case .wrongSize(let key, let size): return "\(key.rawValue) has size \(size). Exactly one byte is required."
        case .readback(let key, let expected, let actual):
            return "\(key.rawValue) expected \(smcHex([expected.rawValue])) but read \(actual)."
        case .externalPowerRequired: return "External power must be connected and readable."
        case .chargingBaselineRequired: return "chargingBaselineRequired"
        }
    }
}

public func smcHex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", Int($0)) }.joined()
}

public struct GuardedSMC {
    private let backend: any SMCBackend

    public init(backend: any SMCBackend) {
        self.backend = backend
    }

    public func write(key: String, size: UInt32, value: UInt8) throws {
        guard let allowedKey = SMCKey(rawValue: key), size == 1, let byte = SMCByte(rawValue: value) else {
            throw SMCHoldError.invalidWrite
        }
        // Check key info again before each hardware operation, including restore.
        _ = try oneByteKey(allowedKey)
        try backend.write(allowedKey, value: byte)
    }

    fileprivate func verify(_ key: SMCKey, equals expected: SMCByte) throws {
        let result = try oneByteKey(key)
        guard result.bytes == [expected.rawValue] else {
            let actual = result.bytes.map(smcHex) ?? result.readError ?? "unavailable"
            throw SMCHoldError.readback(key, expected: expected, actual: actual)
        }
    }

    private func oneByteKey(_ key: SMCKey) throws -> SMCKeyReading {
        guard let result = try backend.read(key) else { throw SMCHoldError.missingKey(key) }
        guard result.size == 1 else { throw SMCHoldError.wrongSize(key, result.size) }
        return result
    }
}

public protocol HoldClock {
    var now: TimeInterval { get }
    var wallNow: TimeInterval { get }
    var interrupted: Bool { get }
    func wait(seconds: TimeInterval, interruptible: Bool)
}

package enum WatchdogAction: Equatable {
    case exit
    case wait
    case restore

    package static func decide(parentAlive: Bool, deadlineReached: Bool, recordPresent: Bool) -> Self {
        guard recordPresent else { return .exit }
        return parentAlive && !deadlineReached ? .wait : .restore
    }
}

public struct HoldBattery: Encodable {
    public let percent: Int?
    public let externalPowerConnected: Bool?
    public let isCharging: Bool?
    public let amperage: Int?

    public init(percent: Int?, externalPowerConnected: Bool?, isCharging: Bool?, amperage: Int?) {
        self.percent = percent
        self.externalPowerConnected = externalPowerConnected
        self.isCharging = isCharging
        self.amperage = amperage
    }

    private enum CodingKeys: String, CodingKey { case percent, externalPowerConnected, isCharging, amperage }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(percent, forKey: .percent)
        try fields.encode(externalPowerConnected, forKey: .externalPowerConnected)
        try fields.encode(isCharging, forKey: .isCharging)
        try fields.encode(amperage, forKey: .amperage)
    }

    fileprivate var reportsStopped: Bool {
        isCharging == false
    }

    fileprivate var reportsCharging: Bool {
        externalPowerConnected == true && isCharging == true
    }
}

public struct SMCRestoreResult {
    public let verified: Bool
    public let recordRemoved: Bool
    public let diagnostics: [String]
}

public struct HoldResult {
    public enum Stop: Equatable {
        case timeUp
        case signal
        case clockGap
        case failure(String)
    }

    public let stop: Stop
    public let chargingStopped: Bool
    public let chargingResumed: Bool
    public let restore: SMCRestoreResult

    package var qualificationExitStatus: Int32 {
        guard restore.verified else { return 5 }
        guard restore.recordRemoved, stop == .timeUp, chargingStopped, chargingResumed else { return 4 }
        return 0
    }
}

public struct SMCHold {
    package static let recoveryCommand = "sudo plimsoll-lab smc-restore"
    package static let recoveryLines = [recoveryCommand, "restart the Mac if that fails"]

    private let smc: GuardedSMC
    private let clock: any HoldClock
    private let battery: () -> HoldBattery

    public init(backend: any SMCBackend, clock: any HoldClock, battery: @escaping () -> HoldBattery) {
        self.smc = GuardedSMC(backend: backend)
        self.clock = clock
        self.battery = battery
    }

    public func run(
        seconds: Int, announceRecovery: ([String]) throws -> Void, prepareInhibit: () throws -> (() -> Void),
        didRestore: () -> Void = {},
        removeRecord: @escaping () throws -> Void, sample: (Int, HoldBattery) -> Void
    ) throws -> HoldResult {
        guard LabCommand.holdSeconds.contains(seconds) else { throw LabUsageError.invalidDuration }
        try verify(.release)
        let baseline = battery()
        try requireExternalPower(baseline)
        guard baseline.reportsCharging else { throw SMCHoldError.chargingBaselineRequired }

        try announceRecovery(Self.recoveryLines)
        let start = clock.now
        let endInhibitWrites = try prepareInhibit()

        var stoppedSamples = 0
        let stop: HoldResult.Stop
        do {
            stop = try inhibit(
                start: start, seconds: seconds, endInhibitWrites: endInhibitWrites,
                sample: sample, stoppedSamples: &stoppedSamples
            )
        } catch {
            stop = .failure(error.localizedDescription)
        }

        let restoration = restore(removeRecord: removeRecord)
        didRestore()
        let resumed = restoration.verified && observeResumption()
        return HoldResult(stop: stop, chargingStopped: stoppedSamples >= 2,
                          chargingResumed: resumed, restore: restoration)
    }

    public func restore(removeRecord: (() throws -> Void)?) -> SMCRestoreResult {
        var diagnostics: [String] = []
        // One attempt plus up to three retries. Each attempt handles both keys
        // independently so an error on one key cannot prevent release of the other.
        for attempt in 1...4 {
            for key in SMCKey.allCases {
                do {
                    try smc.write(key: key.rawValue, size: 1, value: SMCByte.release.rawValue)
                } catch {
                    diagnostics.append("Restore attempt \(attempt) for \(key.rawValue) failed: \(error.localizedDescription)")
                }
            }

            var verified = true
            for key in SMCKey.allCases {
                do {
                    try smc.verify(key, equals: .release)
                } catch {
                    verified = false
                    diagnostics.append("Restore verification attempt \(attempt) failed: \(error.localizedDescription)")
                }
            }

            if verified {
                guard let removeRecord = removeRecord else {
                    return SMCRestoreResult(verified: true, recordRemoved: false, diagnostics: diagnostics)
                }
                do {
                    try removeRecord()
                    return SMCRestoreResult(verified: true, recordRemoved: true, diagnostics: diagnostics)
                } catch {
                    diagnostics.append("Restore verified but the hold record could not be removed: \(error.localizedDescription)")
                    return SMCRestoreResult(verified: true, recordRemoved: false, diagnostics: diagnostics)
                }
            }

            if attempt < 4 { clock.wait(seconds: 1, interruptible: false) }
        }
        return SMCRestoreResult(verified: false, recordRemoved: false, diagnostics: diagnostics)
    }

    package func releaseIsVerified() -> Bool {
        (try? verify(.release)) != nil
    }

    private func inhibit(
        start: TimeInterval, seconds: Int, endInhibitWrites: () -> Void,
        sample: (Int, HoldBattery) -> Void, stoppedSamples: inout Int
    ) throws -> HoldResult.Stop {
        let deadline = start + TimeInterval(seconds)
        var lastSample = clock.wallNow
        do {
            defer { endInhibitWrites() }
            try requireExternalPower(battery())
            for key in SMCKey.allCases {
                if abs(clock.wallNow - lastSample) > 15 { return .clockGap }
                if clock.interrupted { return .signal }
                if clock.now >= deadline { return .timeUp }
                try smc.write(key: key.rawValue, size: 1, value: SMCByte.inhibit.rawValue)
            }
        }
        if abs(clock.wallNow - lastSample) > 15 { return .clockGap }
        try verify(.inhibit)

        var nextSample = clock.now + 5
        while true {
            let wallNow = clock.wallNow
            if abs(wallNow - lastSample) > 15 { return .clockGap }
            if clock.interrupted { return .signal }
            let now = clock.now
            if now >= deadline { return .timeUp }
            if now < nextSample {
                clock.wait(seconds: min(nextSample, deadline) - now, interruptible: true)
                continue
            }
            lastSample = wallNow
            let readings = battery()
            try requireExternalPower(readings)
            try verify(.inhibit)
            let elapsed = clock.now - start
            if elapsed > 15 {
                stoppedSamples = readings.reportsStopped ? stoppedSamples + 1 : 0
            }
            sample(Int(elapsed), readings)
            nextSample = clock.now + 5
        }
    }

    private func verify(_ byte: SMCByte) throws {
        for key in SMCKey.allCases { try smc.verify(key, equals: byte) }
    }

    private func requireExternalPower(_ snapshot: HoldBattery) throws {
        guard snapshot.externalPowerConnected == true else { throw SMCHoldError.externalPowerRequired }
    }

    private func observeResumption() -> Bool {
        let deadline = clock.now + 30
        var consecutiveChargingSamples = 0
        while clock.now <= deadline {
            let reading = battery()
            guard reading.externalPowerConnected == true else { return false }
            consecutiveChargingSamples = reading.reportsCharging ? consecutiveChargingSamples + 1 : 0
            if consecutiveChargingSamples >= 2 { return true }
            let remaining = deadline - clock.now
            if remaining <= 0 { break }
            clock.wait(seconds: min(5, remaining), interruptible: false)
        }
        return false
    }
}
