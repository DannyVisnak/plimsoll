import ChargeCore
import ChargeHardware
import ChargeLab
import ChargePowerUI
import Darwin
import Dispatch
import Foundation
import MachO
import PlimsollPresentation

struct NativeLimitResponse: Codable {
    let result: NativeLimitResult
    let currentLimit: Int?

    init(_ result: NativeLimitResult, _ currentLimit: Int? = nil) {
        self.result = result
        self.currentLimit = currentLimit
    }
}

struct NativeLimitStatus: Codable {
    enum State: String, Codable {
        case ready, unsupported, unplugged, unavailable, busy, externalChange, recoveryRequired, conflict
    }

    let state: State
    let settableLimits: [Int]
    let originalLimit: Int?
    let ownedLimit: Int?
    let revision: UUID?
    let currentLimit: Int?
    let hasRecoveryRecord: Bool
    let canRestore: Bool
    let conflictingApps: [String]?

    init(_ state: State, current: Int? = nil, snapshot: NativeLimitJournal.Snapshot? = nil,
         mayHaveRecord: Bool = false, canRestore: Bool = false, conflictingApps: [String]? = nil) {
        self.state = state
        settableLimits = state == .ready ? NativeLimitPolicy.limits : []
        originalLimit = snapshot?.record.original
        ownedLimit = snapshot?.record.owned
        revision = snapshot?.revision
        currentLimit = current
        hasRecoveryRecord = snapshot != nil || mayHaveRecord
        self.canRestore = canRestore
        self.conflictingApps = conflictingApps
    }

    var fields: PropertyValue {
        .object([
            "state": .string(state.rawValue),
            "settableLimits": .array(settableLimits.map { .integer(Int64($0)) }),
            "originalLimit": originalLimit.map { .integer(Int64($0)) } ?? .null,
            "ownedLimit": ownedLimit.map { .integer(Int64($0)) } ?? .null,
            "revision": revision.map { .string($0.uuidString) } ?? .null,
            "currentLimit": currentLimit.map { .integer(Int64($0)) } ?? .null,
            "hasRecoveryRecord": .bool(hasRecoveryRecord),
            "canRestore": .bool(canRestore)
        ])
    }
}

private struct NativeLimitControl {
    private let client: PowerUIClient
    private let getters: PowerUIGetters
    private let setter: CheckedPowerUIMethod

    static var supportedHost: Bool {
        #if arch(arm64)
        let machine = ProbeEnvironment.machine(profile: [:])
        return geteuid() != 0 && NativeLimitPolicy.supportedHost(
            model: machine.modelIdentifier, version: machine.macOSVersion,
            build: machine.macOSBuild, virtual: machine.isVirtualMachine
        )
        #else
        return false
        #endif
    }

    static var externalPower: Bool { BatteryReader().read()?.externalPowerConnected == true }

    init() throws {
        guard Self.supportedHost else { throw NativeLimitResult.unsupported }
        let powerUI = PowerUI()
        getters = try powerUI.transactionGetters()
        guard getters.enabled.signature == "Q@:^@" else { throw NativeLimitResult.unavailable }
        setter = try powerUI.require(.setLimit)
        client = try powerUI.makeClient(name: executableName) { _ in }
    }

    func currentLimit() throws -> Int? {
        let supported = try client.isSupported(getters.supported)
        let raw = try client.enabledRawUInt64(getters.enabled)
        let limit = try client.limit(getters.limit)
        let output = ReadOnlyProcess.run("/usr/bin/pmset", ["-g", "battlimit"])
        guard output.exitCode == 0 else { return nil }
        let pmset: MCLPMSet
        switch BatteryLimitReading.parse(output.stdout) {
        case .noLimit:
            pmset = .noLimit
        case .entries(let entries):
            let active = entries.filter { $0.terminated != true }
            guard active.allSatisfy({ $0.reason == "manualChargeLimit" }) else { return nil }
            pmset = .entries(active.map(\.soc))
        case .unreadable:
            return nil
        }
        return NativeLimitPolicy.corroboratedLimit(raw: raw, supported: supported, limit: limit, pmset: pmset)
    }

    func write(_ target: Int) throws {
        guard NativeLimitPolicy.limits.contains(target) else { throw NativeLimitResult.invalidLimit }
        try client.setLimit(target, method: setter)
    }
}

enum NativeLimitCommand {
    private static let workerFlag = "--native-limit-worker"

    private enum Request {
        case status, set(Int), restore(UUID?)

        var arguments: [String] {
            switch self {
            case .status: return [NativeLimitCommand.workerFlag, "status"]
            case .set(let target): return [NativeLimitCommand.workerFlag, "set", String(target)]
            case .restore(let revision):
                return [NativeLimitCommand.workerFlag, "restore"] + (revision.map { [$0.uuidString] } ?? [])
            }
        }
    }

    static func status() -> NativeLimitStatus {
        runChild(.status, as: NativeLimitStatus.self) ?? NativeLimitStatus(.unavailable, mayHaveRecord: true)
    }

    static func set(_ target: Int) -> NativeLimitResponse {
        guard NativeLimitPolicy.limits.contains(target) else { return NativeLimitResponse(.invalidLimit) }
        return runChild(.set(target), as: NativeLimitResponse.self) ?? NativeLimitResponse(.notConfirmed)
    }

    static func restore(revision: UUID?) -> NativeLimitResponse {
        runChild(.restore(revision), as: NativeLimitResponse.self) ?? NativeLimitResponse(.notConfirmed)
    }

    static func runWorkerIfRequested(_ arguments: [String]) throws -> Bool {
        guard arguments.first == workerFlag else { return false }
        switch Array(arguments.dropFirst()) {
        case ["status"]:
            try output(statusInWorker())
        case ["restore"]:
            try output(mutateInWorker(.restore(nil)))
        case let options where options.count == 2 && options[0] == "restore":
            guard let revision = UUID(uuidString: options[1]) else { throw ProbeOptions.ArgumentError.invalid }
            try output(mutateInWorker(.restore(revision)))
        case let options where options.count == 2 && options[0] == "set":
            guard let target = Int(options[1]), NativeLimitPolicy.limits.contains(target) else {
                throw ProbeOptions.ArgumentError.invalid
            }
            try output(mutateInWorker(.set(target)))
        default:
            throw ProbeOptions.ArgumentError.invalid
        }
        return true
    }

    static func output<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = try encoder.encode(value)
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    }

    private static func statusInWorker() -> NativeLimitStatus {
        guard geteuid() != 0 else { return NativeLimitStatus(.unsupported) }
        do {
            let directory = NativeLimitJournal.directory
            let binding = NativeLimitIdentity.machineBinding
            let existing = try NativeLimitJournal(at: directory, create: false, machineBinding: binding)
            if let snapshot = try existing.flatMap({ try statusWithLock($0, binding: binding) }) { return snapshot }

            let snapshot = status(for: nil, binding: binding)
            let refreshed = try NativeLimitJournal(at: directory, create: false, machineBinding: binding)
            return try refreshed.flatMap { try statusWithLock($0, binding: binding) } ?? snapshot
        } catch NativeLimitJournal.Failure.busy {
            return NativeLimitStatus(.busy, mayHaveRecord: true)
        } catch {
            return NativeLimitStatus(.recoveryRequired, mayHaveRecord: true)
        }
    }

    private static func statusWithLock(_ journal: NativeLimitJournal, binding: String?) throws -> NativeLimitStatus? {
        do {
            return try journal.withLock(create: false) { status(for: try journal.read(), binding: binding) }
        } catch NativeLimitJournal.Failure.missingLock {
            guard try journal.read() == nil else { throw NativeLimitJournal.Failure.invalidRecord }
            return nil
        }
    }

    private static func status(for snapshot: NativeLimitJournal.Snapshot?, binding: String?) -> NativeLimitStatus {
        guard NativeLimitControl.supportedHost else { return NativeLimitStatus(.unsupported, snapshot: snapshot) }
        guard binding != nil, NativeLimitIdentity.isActiveConsoleUser else {
            return NativeLimitStatus(.unavailable, snapshot: snapshot)
        }
        let record = snapshot?.record
        guard let control = try? NativeLimitControl(), let current = try? control.currentLimit() else {
            return NativeLimitStatus(.unavailable, snapshot: snapshot)
        }
        let restorePlan = NativeLimitPolicy.planRestore(current: current, record: record)
        if restorePlan == .clear {
            return NativeLimitStatus(.recoveryRequired, current: current, snapshot: snapshot, canRestore: true)
        }
        if restorePlan == .refuse(.externalChange) {
            return NativeLimitStatus(.externalChange, current: current, snapshot: snapshot)
        }
        guard NativeLimitControl.externalPower else {
            return NativeLimitStatus(.unplugged, current: current, snapshot: snapshot)
        }
        guard let conflicts = CapabilityProbe.runningChargeTools() else {
            return NativeLimitStatus(.unavailable, current: current, snapshot: snapshot)
        }
        guard conflicts.isEmpty else {
            return NativeLimitStatus(.conflict, current: current, snapshot: snapshot, conflictingApps: conflicts)
        }
        guard (try? LocalChargingStore.automationRequiresRecovery()) == false else {
            return NativeLimitStatus(.recoveryRequired, current: current, snapshot: snapshot)
        }
        let canRestore = record.map { restorePlan == .write($0.original) } ?? false
        if record?.pending != nil {
            return NativeLimitStatus(.recoveryRequired, current: current, snapshot: snapshot, canRestore: canRestore)
        }
        let state: NativeLimitStatus.State = NativeLimitPolicy.limits.contains(current) ? .ready : .unavailable
        return NativeLimitStatus(state, current: current, snapshot: snapshot, canRestore: canRestore)
    }

    private static func mutateInWorker(_ request: Request) -> NativeLimitResponse {
        guard geteuid() != 0 else { return NativeLimitResponse(.unsupported) }
        let create: Bool
        let expected: UUID?
        switch request {
        case .set:
            guard NativeLimitControl.supportedHost else { return NativeLimitResponse(.unsupported) }
            guard NativeLimitControl.externalPower else { return NativeLimitResponse(.unplugged) }
            expected = nil
            create = true
        case .restore(let revision):
            expected = revision
            create = false
        case .status:
            return NativeLimitResponse(.unavailable)
        }

        let directory = NativeLimitJournal.directory
        let binding = NativeLimitIdentity.machineBinding
        let noRecord = NativeLimitResponse(expected == nil ? .noRecord : .revisionMismatch)
        do {
            if !create {
                guard let journal = try NativeLimitJournal(at: directory, create: false, machineBinding: binding),
                      try journal.read() != nil else { return noRecord }
            }
            guard NativeLimitIdentity.isActiveConsoleUser else { return NativeLimitResponse(.unavailable) }
            guard binding != nil else { return NativeLimitResponse(create ? .unavailable : .recoveryRequired) }
            return try NativeLimitMachineLock.withLock { machineLock in
                try requireMutationAuthority(machineLock)
                guard let journal = try NativeLimitJournal(at: directory, create: create, machineBinding: binding) else {
                    return noRecord
                }
                return try journal.withLock(create: create) {
                    let snapshot = try journal.read()
                    guard NativeLimitJournal.matches(expected, stored: snapshot) else {
                        return NativeLimitResponse(.revisionMismatch)
                    }
                    if !create && snapshot == nil { return noRecord }
                    return try mutate(request, record: snapshot?.record, journal: journal, machineLock: machineLock)
                }
            }
        } catch let reason as NativeLimitResult {
            return NativeLimitResponse(reason)
        } catch NativeLimitJournal.Failure.busy {
            return NativeLimitResponse(.busy)
        } catch NativeLimitJournal.Failure.missingLock {
            if let journal = try? NativeLimitJournal(at: directory, create: false, machineBinding: binding),
               (try? journal.read() == nil) == true {
                return noRecord
            }
            return NativeLimitResponse(.recoveryRequired)
        } catch is NativeLimitJournal.Failure {
            return NativeLimitResponse(.recoveryRequired)
        } catch {
            return NativeLimitResponse(.unavailable)
        }
    }

    private static func mutate(_ request: Request, record: NativeLimitRecord?, journal: NativeLimitJournal,
                               machineLock: NativeLimitMachineLock) throws -> NativeLimitResponse {
        try requireMutationAuthority(machineLock)
        let control = try NativeLimitControl()
        guard let current = try control.currentLimit() else { return NativeLimitResponse(.unavailable) }
        switch request {
        case .set(let target):
            switch NativeLimitPolicy.planSet(target, current: current, record: record) {
            case .refuse(let reason): return NativeLimitResponse(reason, current)
            case .unchanged: return NativeLimitResponse(.unchanged, current)
            case .write(let pending):
                return try performWrite(pending, replacing: record, current: current, control: control,
                                        journal: journal, machineLock: machineLock, success: .applied)
            }
        case .restore:
            switch NativeLimitPolicy.planRestore(current: current, record: record) {
            case .refuse(let reason): return NativeLimitResponse(reason, current)
            case .clear:
                try requireMutationAuthority(machineLock)
                try journal.clear()
                return NativeLimitResponse(.restored, current)
            case .write(let target):
                let pending = NativeLimitRecord(original: target, owned: current, pending: target)
                return try performWrite(pending, replacing: record, current: current, control: control,
                                        journal: journal, machineLock: machineLock, success: .restored)
            }
        case .status: return NativeLimitResponse(.unavailable)
        }
    }

    private static func requireMutationAuthority(_ machineLock: NativeLimitMachineLock) throws {
        try machineLock.validate()
        guard NativeLimitIdentity.isActiveConsoleUser else { throw NativeLimitResult.unavailable }
    }

    private static func performWrite(_ pending: NativeLimitRecord, replacing previous: NativeLimitRecord?,
                                     current: Int, control: NativeLimitControl, journal: NativeLimitJournal,
                                     machineLock: NativeLimitMachineLock, success: NativeLimitResult) throws
        -> NativeLimitResponse {
        guard let target = pending.pending, let conflicts = CapabilityProbe.runningChargeTools() else {
            return NativeLimitResponse(.unavailable, current)
        }
        guard conflicts.isEmpty else { return NativeLimitResponse(.conflict, current) }
        try requireMutationAuthority(machineLock)
        try machineLock.requireAutomationIdle()
        try journal.save(pending)

        let running = CapabilityProbe.runningChargeTools()
        let before = try control.currentLimit()
        let pluggedIn = NativeLimitControl.externalPower
        try requireMutationAuthority(machineLock)
        guard before == current, pluggedIn, running?.isEmpty == true else {
            if let previous = previous { try journal.save(previous) } else { try journal.clear() }
            if let before = before, before != current { return NativeLimitResponse(.externalChange, before) }
            if !pluggedIn { return NativeLimitResponse(.unplugged, before) }
            if let running = running, !running.isEmpty { return NativeLimitResponse(.conflict, before) }
            return NativeLimitResponse(.unavailable, before)
        }

        let succeeded: Bool
        do {
            try control.write(target)
            succeeded = true
        } catch {
            succeeded = false
        }
        Thread.sleep(forTimeInterval: 2)
        let after = try? control.currentLimit()
        guard succeeded, after == target else { return NativeLimitResponse(.notConfirmed, after) }
        do {
            if let confirmed = pending.confirming(target) {
                try journal.save(confirmed)
            } else {
                try journal.clear()
            }
        } catch {
            return NativeLimitResponse(.notConfirmed, after)
        }
        return NativeLimitResponse(success, after)
    }

    private static func runChild<T: Decodable>(_ request: Request, as type: T.Type) -> T? {
        guard let executable = runningExecutable() else { return nil }
        let process = Process()
        let output = Pipe()
        let finished = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = request.arguments
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        try? output.fileHandleForWriting.close()
        if finished.wait(timeout: .now() + 8) == .timedOut {
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            return nil
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let data = try? output.fileHandleForReading.readToEnd() else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func runningExecutable() -> URL? {
        var size = UInt32(PATH_MAX)
        var path = [CChar](repeating: 0, count: Int(size))
        let result = path.withUnsafeMutableBufferPointer { _NSGetExecutablePath($0.baseAddress!, &size) }
        if result != 0 {
            guard Int(size) > path.count else { return nil }
            path = [CChar](repeating: 0, count: Int(size))
            let retry = path.withUnsafeMutableBufferPointer { _NSGetExecutablePath($0.baseAddress!, &size) }
            guard retry == 0 else { return nil }
        }
        let name = path.withUnsafeBufferPointer { String(validatingUTF8: $0.baseAddress!) }
        guard let name = name, !name.isEmpty else { return nil }
        let executable = URL(fileURLWithPath: name).resolvingSymlinksInPath()
        return FileManager.default.isExecutableFile(atPath: executable.path) ? executable : nil
    }
}
