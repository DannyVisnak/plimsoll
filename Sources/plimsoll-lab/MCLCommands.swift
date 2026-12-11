import ChargePowerUI
import ChargeCore
import ChargeHardware
import ChargeLab
import Darwin
import Foundation

private struct MCLReport: Codable {
    struct Entry: Codable {
        let soc: Int?
        let reason: String?
        let terminated: Bool?
        let noChargeToFull: Bool?
        let drain: Bool?
        let owner: Int?

        init(_ entry: BatteryLimitReading.Entry) {
            soc = entry.soc
            reason = entry.reason
            terminated = entry.terminated
            noChargeToFull = entry.noChargeToFull
            drain = entry.drain
            owner = entry.owner
        }

        var line: String {
            "  soc=\(display(soc)) reason=\(display(reason?.debugDescription)) terminated=\(display(terminated)) "
                + "noChargeToFull=\(display(noChargeToFull)) drain=\(display(drain)) owner=\(display(owner))"
        }
    }

    let state: MCLState
    let pmsetEntries: [Entry]
    let enabledRawUInt64: UInt64?

    var summary: String {
        let status: String
        switch state.pmset {
        case .noLimit: status = "no limit"
        case .entries: status = "entries"
        case .unreadable: status = "unreadable"
        }
        let raw = enabledRawUInt64.map { " enabledRawUInt64=\($0)" } ?? ""
        return "supported=\(state.supported) enabled=\(state.enabled)\(raw) limit=\(display(state.limit)) "
            + "pmset=\(status) pmsetEffectiveLimit=\(display(state.pmset.effectiveLimit))"
    }

    var text: String { ([summary] + pmsetEntries.map(\.line)).joined(separator: "\n") }

    static func pmsetEvidence() -> (state: MCLPMSet, entries: [Entry]) {
        let process = ReadOnlyProcess.run("/usr/bin/pmset", ["-g", "battlimit"])
        let reading: BatteryLimitReading = process.exitCode == 0 ? BatteryLimitReading.parse(process.stdout) : .unreadable
        switch reading {
        case .noLimit:
            return (.noLimit, [])
        case .entries(let parsed):
            return (.entries(parsed.filter { $0.terminated != true }.map(\.soc)), parsed.map(Entry.init))
        case .unreadable:
            return (.unreadable, [])
        }
    }

    static func read(client: PowerUIClient, getters: PowerUIGetters) throws -> MCLReport {
        let supported = try client.isSupported(getters.supported)
        let enabled: Bool
        let enabledRawUInt64: UInt64?
        let limit: Int?
        let evidence: (state: MCLPMSet, entries: [Entry])
        if getters.enabled.signature == "Q@:^@" {
            let raw = try client.enabledRawUInt64(getters.enabled)
            limit = try client.limit(getters.limit)
            evidence = pmsetEvidence()
            guard let interpreted = MCLState.enabledFromObservedRaw(
                raw, supported: supported, limit: limit, pmset: evidence.state
            ) else {
                throw LabFailure("The PowerUI and pmset readings do not establish a safely restorable state.")
            }
            enabled = interpreted
            enabledRawUInt64 = raw
        } else {
            enabled = try client.isEnabled(getters.enabled)
            limit = try client.limit(getters.limit)
            evidence = pmsetEvidence()
            enabledRawUInt64 = nil
        }
        return MCLReport(
            state: MCLState(supported: supported, enabled: enabled, limit: limit, pmset: evidence.state),
            pmsetEntries: evidence.entries, enabledRawUInt64: enabledRawUInt64
        )
    }
}

private struct MCLReadDiagnostic: Codable {
    let supported: Bool
    let enabledRawUInt64: UInt64
    let limit: Int?
    let pmset: MCLPMSet
    let pmsetEntries: [MCLReport.Entry]

    var summary: String {
        let status: String
        switch pmset {
        case .noLimit: status = "no limit"
        case .entries: status = "entries"
        case .unreadable: status = "unreadable"
        }
        return "supported=\(supported) enabled=unavailable enabledRawUInt64=\(enabledRawUInt64) "
            + "limit=\(display(limit)) pmset=\(status) pmsetEffectiveLimit=\(display(pmset.effectiveLimit))"
    }

    var text: String { ([summary] + pmsetEntries.map(\.line)).joined(separator: "\n") }

    static func read(client: PowerUIClient, getters: PowerUIGetters) throws -> MCLReadDiagnostic {
        let supported = try client.isSupported(getters.supported)
        let enabledRawUInt64 = try client.enabledRawUInt64(getters.enabled)
        let limit = try client.limit(getters.limit)
        let evidence = MCLReport.pmsetEvidence()
        return MCLReadDiagnostic(
            supported: supported, enabledRawUInt64: enabledRawUInt64,
            limit: limit, pmset: evidence.state, pmsetEntries: evidence.entries
        )
    }
}

private enum MCLReadResult: Codable {
    case report(MCLReport)
    case diagnostic(MCLReadDiagnostic)

    private enum CodingKeys: String, CodingKey { case enabledRawUInt64 }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.enabledRawUInt64) {
            self = .diagnostic(try MCLReadDiagnostic(from: decoder))
        } else {
            self = .report(try MCLReport(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .report(let report): try report.encode(to: encoder)
        case .diagnostic(let report): try report.encode(to: encoder)
        }
    }

    var text: String {
        switch self {
        case .report(let report): report.text
        case .diagnostic(let report): report.text
        }
    }
}

private struct MCLRecord: Codable {
    let previousEnabled: Bool
    let previousLimit: Int?
    let previousPMSet: MCLPMSet
    let requestedLimit: Int
    let time: Date

    init(previous: MCLState, requestedLimit: Int) {
        self.previousEnabled = previous.enabled
        self.previousLimit = previous.limit
        self.previousPMSet = previous.pmset
        self.requestedLimit = requestedLimit
        self.time = Date()
    }

    private enum CodingKeys: String, CodingKey { case previousEnabled, previousLimit, previousPMSet, requestedLimit, time }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(previousEnabled, forKey: .previousEnabled)
        try fields.encode(previousLimit, forKey: .previousLimit)
        try fields.encode(previousPMSet, forKey: .previousPMSet)
        try fields.encode(requestedLimit, forKey: .requestedLimit)
        try fields.encode(time, forKey: .time)
    }

    var previous: MCLState {
        MCLState(supported: true, enabled: previousEnabled, limit: previousLimit, pmset: previousPMSet)
    }

    func validate() throws {
        guard previous.isRecoverable, LabCommand.limitPercent.contains(requestedLimit) else {
            throw LabFailure("The MCL recovery record has no safely restorable state.")
        }
    }

    func matchesPrevious(_ actual: MCLState) -> Bool {
        guard previousEnabled else { return actual.matchesDisabled }
        guard let limit = previousLimit else { return false }
        return actual.enabled && actual.matchesLimit(limit)
    }
}

private enum MCLAction: String, Codable {
    case set = "set limit"
    case disable = "disable limit"
    case fallback = "set 100% as the no-limit fallback"
    case alreadyRestored = "previous state already verified"
}

private struct MCLMutation: Codable {
    let before: MCLReport
    let after: MCLReport
    let action: MCLAction
    let actionSucceeded: Bool
}

struct PowerUIChildExit: Error {
    let status: Int32
}

enum MCLCommands {
    static let workerFlag = "--powerui-worker"
    private static let recovery = "plimsoll-lab mcl-restore --yes"

    enum Worker: String {
        case read
        case prepareSet = "prepare-set"
        case applySet = "apply-set"
        case restore
    }

    static func info() -> Int32 {
        PowerUI().printMetadata()
        return 0
    }

    static func read(json: Bool) throws -> Int32 {
        let report: MCLReadResult = try child(.read)
        try show(report, json: json) { report.text }
        return 0
    }

    static func set(percent: Int) throws -> Int32 {
        guard LabCommand.limitPercent.contains(percent) else { throw LabUsageError.invalidPercent }
        let directory = try LabStateDirectory.mcl()
        let lock = try directory.acquireLock()
        try directory.requireNoRecord(recovery: recovery)
        let before: MCLReport = try child(.prepareSet, lock: lock)
        print("Before \(before.summary)")
        guard before.state.supported else { throw LabFailure("PowerUI reports that MCL is unsupported.") }
        guard before.state.isRecoverable else {
            throw LabFailure("The PowerUI and pmset readings do not establish a safely restorable state.")
        }

        try directory.createRecord(MCLRecord(previous: before.state, requestedLimit: percent))
        defer { labError("Recovery command: \(recovery)") }

        let result: MCLMutation = try child(.applySet, lock: lock)
        print("After \(result.after.summary)")
        let matches = result.after.state.matchesLimit(percent)
        print("Readback matches requested \(percent)%: \(matches ? "yes" : "no").")
        return result.actionSucceeded && matches ? 0 : 4
    }

    static func restore() throws -> Int32 {
        let directory = try LabStateDirectory.mcl()
        let lock = try directory.acquireLock()
        return try withExtendedLifetime(lock) {
            let record = try directory.readRecord(as: MCLRecord.self)
            try record.validate()
            let result: MCLMutation = try child(.restore, lock: lock)
            print("Before \(result.before.summary)")
            print("Restore action: \(result.action.rawValue).")
            print("After \(result.after.summary)")
            let matches: Bool
            switch result.action {
            case .fallback:
                matches = !record.previousEnabled && result.after.state.matchesLimit(100)
            case .set, .disable, .alreadyRestored:
                matches = record.matchesPrevious(result.after.state)
            }
            print("Restore readback matches: \(matches ? "yes" : "no").")
            guard matches, result.actionSucceeded else {
                labError("MCL recovery record retained.")
                return 4
            }
            try directory.removeRecord()
            print("MCL recovery record removed.")
            return 0
        }
    }

    static func runWorker(_ worker: Worker) throws -> Int32 {
        guard geteuid() != 0 else { throw LabUsageError.requiresNonRoot("PowerUI worker") }
        return try autoreleasepool {
            let stateDirectory: LabStateDirectory?
            if worker == .read {
                stateDirectory = nil
            } else {
                let directory = try LabStateDirectory.mcl()
                try directory.requireInheritedLock()
                stateDirectory = directory
            }

            let powerUI = PowerUI()
            // Check every required signature before creating the instance.
            switch worker {
            case .read:
                let getters = try powerUI.readOnlyDiagnosticGetters()
                let client = try powerUI.makeClient()
                if getters.enabled.signature == "Q@:^@" {
                    let report = try MCLReadDiagnostic.read(client: client, getters: getters)
                    try show(MCLReadResult.diagnostic(report), json: true) { report.text }
                } else {
                    let report = try MCLReport.read(client: client, getters: getters)
                    try show(MCLReadResult.report(report), json: true) { report.text }
                }
            case .prepareSet:
                let getters = try powerUI.transactionGetters()
                _ = try powerUI.require(.setLimit)
                let client = try powerUI.makeClient()
                let report = try MCLReport.read(client: client, getters: getters)
                try show(report, json: true) { report.text }
            case .applySet, .restore:
                let getters = try powerUI.transactionGetters()
                guard let directory = stateDirectory else {
                    throw LabFailure("The PowerUI worker requires the parent transaction lock.")
                }
                let record = try directory.readRecord(as: MCLRecord.self)
                try record.validate()
                let result = try mutate(worker: worker, record: record, powerUI: powerUI, getters: getters)
                try show(result, json: true) { result.after.text }
            }
            return 0
        }
    }

    private static func mutate(
        worker: Worker, record: MCLRecord, powerUI: PowerUI, getters: PowerUIGetters
    ) throws -> MCLMutation {
        let action: MCLAction
        let method: CheckedPowerUIMethod
        let target: Int?
        if worker == .applySet || record.previousEnabled {
            action = .set
            method = try powerUI.require(.setLimit)
            target = worker == .applySet ? record.requestedLimit : record.previousLimit
        } else {
            let plan = try disabledRestorePlan(powerUI)
            action = plan.action
            method = plan.method
            target = action == .fallback ? 100 : nil
        }

        let client = try powerUI.makeClient()
        let before = try MCLReport.read(client: client, getters: getters)
        guard before.state.supported else { throw LabFailure("PowerUI reports that MCL is unsupported.") }
        if worker == .applySet {
            guard before.state == record.previous else {
                throw LabFailure("Native state changed after the recovery record was captured. Setter skipped.")
            }
        } else if record.matchesPrevious(before.state) {
            return MCLMutation(before: before, after: before, action: .alreadyRestored, actionSucceeded: true)
        }

        let succeeded: Bool
        do {
            if let target = target {
                try client.setLimit(target, method: method)
            } else {
                try client.disable(method)
            }
            succeeded = true
        } catch {
            // A failed call can still have changed state. Read back once and
            // keep the record so the owner can explicitly restore.
            labError(error.localizedDescription)
            succeeded = false
        }

        Thread.sleep(forTimeInterval: 2)
        let after = try MCLReport.read(client: client, getters: getters)
        return MCLMutation(before: before, after: after, action: action, actionSucceeded: succeeded)
    }

    private static func disabledRestorePlan(_ powerUI: PowerUI) throws -> (
        action: MCLAction, method: CheckedPowerUIMethod
    ) {
        do {
            return (.disable, try powerUI.require(.disable))
        } catch {
            labError(error.localizedDescription)
            return (.fallback, try powerUI.require(.setLimit))
        }
    }

    private static func child<T: Decodable>(_ worker: Worker, lock: LabRecordLock? = nil) throws -> T {
        let process = Process()
        guard let path = runningLabExecutableURL() else {
            throw LabFailure("Could not locate the running plimsoll-lab executable.")
        }
        let output = Pipe()
        process.executableURL = path
        process.arguments = [workerFlag, worker.rawValue]
        process.standardInput = lock?.handle ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.standardError

        do {
            try process.run()
        } catch {
            throw LabFailure("Could not launch PowerUI child \(worker.rawValue): \(error.localizedDescription)")
        }
        try? output.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let status = process.terminationStatus
        switch process.terminationReason {
        case .exit:
            labError("PowerUI child \(worker.rawValue) exited with status \(status).")
            guard status == 0 else { throw PowerUIChildExit(status: status) }
        case .uncaughtSignal:
            labError("PowerUI child \(worker.rawValue) terminated by signal \(status) during the isolated operation.")
            throw PowerUIChildExit(status: 128 + status)
        @unknown default:
            throw LabFailure("PowerUI child \(worker.rawValue) returned status \(status) with an unknown termination reason.")
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LabFailure("PowerUI child \(worker.rawValue) returned invalid data: \(error.localizedDescription)")
        }
    }
}
