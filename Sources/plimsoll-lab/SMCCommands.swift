import ChargePowerUI
import ChargeHardware
import ChargeLab
import CoreFoundation
import Darwin
import Dispatch
import Foundation
import IOKit.pwr_mgt

final class SignalClock: HoldClock {
    private let origin = ContinuousClock().now
    private let wake = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "plimsoll-lab.signals")
    private var receivedSignal = false
    private var sources: [DispatchSourceSignal] = []

    var now: TimeInterval {
        let duration = origin.duration(to: ContinuousClock().now).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }

    var wallNow: TimeInterval { Date().timeIntervalSince1970 }

    var interrupted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return receivedSignal
    }

    func wait(seconds: TimeInterval, interruptible: Bool) {
        if interruptible {
            if !interrupted { _ = wake.wait(timeout: .now() + seconds) }
        } else {
            Thread.sleep(forTimeInterval: seconds)
        }
    }

    func arm() {
        let registered = DispatchGroup()
        let signals = [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP]
        for number in signals {
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [weak self] in self?.interrupt() }
            registered.enter()
            source.setRegistrationHandler { registered.leave() }
            sources.append(source)
            source.resume()
        }
        // A default signal may still stop setup here, before any inhibit write.
        // Wait for delivery sources to register before switching to SIG_IGN.
        registered.wait()
        for number in signals { _ = signal(number, SIG_IGN) }
    }

    private func interrupt() {
        lock.lock()
        receivedSignal = true
        lock.unlock()
        wake.signal()
    }

    deinit {
        for source in sources { source.cancel() }
    }
}

private final class HoldPowerAssertion {
    private var assertionID: IOPMAssertionID?

    init() throws {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "plimsoll-lab SMC hold" as CFString, &id
        )
        guard result == kIOReturnSuccess else {
            throw LabFailure("Could not prevent idle sleep for the SMC hold (IOKit status \(result)).")
        }
        assertionID = id
    }

    func release() {
        guard let id = assertionID else { return }
        assertionID = nil
        _ = IOPMAssertionRelease(id)
    }

    deinit { release() }
}

private struct HoldRecord: Encodable {
    let startTime: Date
    let pid: Int32
    let keys: [String]
    let previousValues: [String: UInt8]
    let plannedEnd: Date
}

private struct SMCReport: Encodable {
    struct Key: Encodable {
        let name: String
        let present: Bool?
        let size: UInt32?
        let type: String?
        let hexValue: String?
        let error: String?

        private enum CodingKeys: String, CodingKey { case name, present, size, type, hexValue, error }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(name, forKey: .name)
            try fields.encode(present, forKey: .present)
            try fields.encode(size, forKey: .size)
            try fields.encode(type, forKey: .type)
            try fields.encode(hexValue, forKey: .hexValue)
            try fields.encodeIfPresent(error, forKey: .error)
        }

        var line: String {
            let presence = present.map { $0 ? "present" : "missing" } ?? "presence unknown"
            let detail = "size=\(display(size)) type=\(display(type)) hex=\(display(hexValue))"
            let suffix = error.map { " error=\($0)" } ?? ""
            return "\(name) \(presence) \(detail)\(suffix)"
        }
    }

    let keys: [Key]
    let battery: HoldBattery

    var text: String { (keys.map(\.line) + [SMCCommands.batteryLine(battery)]).joined(separator: "\n") }
}

enum SMCCommands {
    static func read(json: Bool) throws -> Int32 {
        let backend = Result { try LabSMC() }
        let keys = SMCKey.allCases.map { key -> SMCReport.Key in
            do {
                guard let reading = try backend.get().read(key) else {
                    return .init(name: key.rawValue, present: false, size: nil, type: nil, hexValue: nil, error: nil)
                }
                return .init(name: key.rawValue, present: true, size: reading.size, type: reading.type,
                             hexValue: reading.bytes.map(smcHex), error: reading.readError)
            } catch {
                return .init(name: key.rawValue, present: nil, size: nil, type: nil,
                             hexValue: nil, error: error.localizedDescription)
            }
        }
        let report = SMCReport(keys: keys, battery: battery())
        try show(report, json: json) { report.text }
        return 0
    }

    static func hold(seconds: Int, json: Bool) throws -> Int32 {
        try requireRoot("smc-hold")
        let output = DispatchQueue(label: "plimsoll-lab.samples")
        _ = signal(SIGPIPE, SIG_IGN)
        let result = try performHold(seconds: seconds, json: json) { elapsed, sample in
            guard !json else { return }
            // A blocked pipe or terminal must not delay the hardware restore.
            let line = "elapsed=\(elapsed)s \(batteryLine(sample)) CH0B=02 CH0C=02"
            output.async {
                print(line)
                fflush(stdout)
            }
        }

        reportRestoreDiagnostics(result.restore)
        if json {
            let machine = ProbeEnvironment.machine(profile: [:])
            let host = SMCHoldEvidence.Host(modelIdentifier: machine.modelIdentifier, macOSVersion: machine.macOSVersion,
                                            macOSBuild: machine.macOSBuild, isVirtualMachine: machine.isVirtualMachine)
            try show(SMCHoldEvidence(host: host, requestedSeconds: seconds, result: result), json: true) { "" }
            return result.qualificationExitStatus
        }
        output.sync {
            switch result.stop {
            case .timeUp: print("Hold ended: time is up.")
            case .signal: print("Hold ended: signal received.")
            case .clockGap: print("Hold ended early: system sleep or a wall-clock jump was detected.")
            case .failure(let reason): labError("Hold aborted: \(reason)")
            }
            print("Charging stopped during hold: \(yesNo(result.chargingStopped)).")
            print("Charging resumed within 30 seconds after restore: \(yesNo(result.chargingResumed)).")
            print("Restore readback verified: \(yesNo(result.restore.verified)).")
        }
        return result.qualificationExitStatus
    }

    private static func performHold(seconds: Int, json: Bool, sample: (Int, HoldBattery) -> Void) throws -> HoldResult {
        let directory = try LabStateDirectory.smc()
        let transaction = try directory.acquireLock()
        return try withExtendedLifetime(transaction) {
            try directory.requireNoRecord(recovery: SMCHold.recoveryCommand)
            let backend = try LabSMC()
            let clock = SignalClock()
            let assertion = try HoldPowerAssertion()
            let hold = SMCHold(backend: backend, clock: clock, battery: battery)
            return try hold.run(
                seconds: seconds,
                announceRecovery: { recovery in
                    let recoveryStream = json ? stderr : stdout
                    for line in recovery { fputs(line + "\n", recoveryStream) }
                    fputs("SMC recovery record: \(directory.recordPath)\n", recoveryStream)
                    guard fflush(recoveryStream) == 0, ferror(recoveryStream) == 0 else {
                        throw LabFailure("Could not flush the SMC recovery instructions.")
                    }
                },
                prepareInhibit: {
                    clock.arm()
                    let start = Date()
                    let uptimeEnd = DispatchTime.now() + .seconds(seconds)
                    let keys = SMCKey.allCases.map(\.rawValue)
                    let record = HoldRecord(
                        startTime: start, pid: getpid(), keys: keys,
                        previousValues: Dictionary(uniqueKeysWithValues: keys.map { ($0, SMCByte.release.rawValue) }),
                        plannedEnd: start.addingTimeInterval(TimeInterval(seconds))
                    )
                    try directory.createRecord(record)
                    guard case .acquired(let inhibitLock) = try directory.tryLockRecord() else {
                        throw LabFailure("Could not lock the SMC recovery record before the hold.")
                    }
                    try SMCWatchdog.start(
                        parent: record.pid, plannedEnd: record.plannedEnd,
                        uptimeEnd: uptimeEnd, transaction: transaction
                    )
                    // Dropping this lock marks the last point when the parent could write 02.
                    return { _ = try? inhibitLock.handle.close() }
                },
                didRestore: assertion.release,
                removeRecord: directory.removeRecord,
                sample: sample
            )
        }
    }

    static func restore() throws -> Int32 {
        try requireRoot("smc-restore")
        let directory = try LabStateDirectory.smc()
        let attempt: Result<SMCRestoreResult, Error>
        do {
            let transaction = try directory.acquireLock()
            attempt = withExtendedLifetime(transaction) {
                Result {
                    let backend = try LabSMC()
                    let clock = SignalClock()
                    clock.arm()
                    return SMCHold(backend: backend, clock: clock, battery: battery)
                        .restore(removeRecord: directory.removeRecord)
                }
            }
        }
        _ = signal(SIGPIPE, SIG_IGN)
        switch attempt {
        case .success(let result):
            reportRestoreDiagnostics(result)
            print("Restore readback verified: \(yesNo(result.verified)).")
            return status(of: result)
        case .failure(let error):
            labError("Could not open AppleSMC for restore: \(error.localizedDescription)")
            print("Restore readback verified: no.")
            manualRecovery()
            return 5
        }
    }

    private static func requireRoot(_ command: String) throws {
        guard geteuid() == 0 else { throw LabFailure("\(command) requires effective uid 0. Run it with sudo.") }
    }

    static func battery() -> HoldBattery {
        let properties = BatteryReader().registryProperties() ?? [:]
        let amperage = (properties["InstantAmperage"] as? NSNumber) ?? (properties["Amperage"] as? NSNumber)
        return HoldBattery(
            percent: BatteryReader.capacityPercent(from: properties),
            externalPowerConnected: (properties["ExternalConnected"] as? NSNumber)?.boolValue,
            isCharging: (properties["IsCharging"] as? NSNumber)?.boolValue,
            amperage: amperage.flatMap { Int(exactly: $0.int64Value) }
        )
    }

    fileprivate static func batteryLine(_ sample: HoldBattery) -> String {
        let amps = sample.amperage.map { "\($0)mA" } ?? "unavailable"
        return "percent=\(display(sample.percent)) externalPower=\(display(sample.externalPowerConnected)) "
            + "isCharging=\(display(sample.isCharging)) amperage=\(amps)"
    }

    private static func reportRestoreDiagnostics(_ result: SMCRestoreResult) {
        for diagnostic in result.diagnostics { labError(diagnostic) }
        if !result.verified || !result.recordRemoved { manualRecovery() }
    }

    private static func status(of result: SMCRestoreResult) -> Int32 {
        guard result.verified else { return 5 }
        return result.recordRemoved ? 0 : 4
    }

    private static func manualRecovery() {
        for line in SMCHold.recoveryLines { labError(line) }
    }

    private static func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }
}
