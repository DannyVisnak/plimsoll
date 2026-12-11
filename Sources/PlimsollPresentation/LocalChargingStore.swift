import ChargeCore
import Darwin
import Foundation

public enum ChargePreset: String, Codable, Equatable, Sendable {
    case dock
    case travel
}

public struct ChargePresetRequest: Equatable, Sendable {
    public let preset: ChargePreset
    public let limit: Int
}

public struct ChargingTimelineEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case powerConnected
        case powerDisconnected
        case chargingStarted
        case chargingStopped
        case limitChanged
        case presetApplied
        case aboveLimitObserved
        case aboveLimitCleared
    }

    public enum Cause: String, Codable, Sendable {
        case unknown
        case manualPreset
    }

    public let occurredAt: Date
    public let kind: Kind
    public let cause: Cause
    public let previousLimit: Int?
    public let limit: Int?
    public let batteryPercent: Int?
    public let preset: ChargePreset?
}

public struct AutomationJournalEntry: Codable, Equatable {
    public let occurredAt: Date
    public let event: ChargeAutomation.Event
}

public struct ChargingHistoryRow: Equatable, Sendable {
    public enum Automation: Equatable, Sendable {
        case refused, commandConfirmed, commandDeclined, commandUncertain, expiredLeaseCleared
        case topUpEnding, topUpFinished, departureMissed, departureSatisfied

        fileprivate init?(_ event: ChargeAutomation.Event) {
            switch event {
            case .refused: self = .refused
            case .commandProposed: return nil
            case .commandConfirmed: self = .commandConfirmed
            case .commandDeclined: self = .commandDeclined
            case .commandUncertain: self = .commandUncertain
            case .expiredLeaseCleared: self = .expiredLeaseCleared
            case .topUpEnding: self = .topUpEnding
            case .topUpFinished: self = .topUpFinished
            case .departureMissed: self = .departureMissed
            case .departureSatisfied: self = .departureSatisfied
            }
        }
    }

    public enum Content: Equatable, Sendable {
        case timeline(ChargingTimelineEvent)
        case automation(Automation)
    }

    public let occurredAt: Date
    public let content: Content
}

public actor LocalChargingStore {
    public struct Retention: Sendable {
        let maximumAge: TimeInterval
        let maximumEvents: Int

        public init(maximumAge: TimeInterval = 30 * 24 * 60 * 60, maximumEvents: Int = 512) {
            self.maximumAge = maximumAge.isFinite ? min(30 * 24 * 60 * 60, max(0, maximumAge)) : 30 * 24 * 60 * 60
            self.maximumEvents = min(512, max(0, maximumEvents))
        }
    }

    public enum Failure: Error {
        case storageUnavailable
        case invalidState
        case busy
        case automationRecoveryRequired
    }

    private struct Archive: Codable, Equatable {
        var schemaVersion = 1
        var presets: [String: Int] = [:]
        var checkpoint: Checkpoint?
        var ignoreSamplesThrough: Date?
        var events: [ChargingTimelineEvent] = []
        var automation: AutomationJournal?
    }

    private struct AutomationJournal: Codable, Equatable {
        var state = ChargeAutomation.State()
        var events: [AutomationJournalEntry] = []
        var clearedThrough: Date?
    }

    private struct Checkpoint: Codable, Equatable {
        let sampledAt: Date
        let externalPower: Bool
        let charging: Bool
        let limit: Int?
        let aboveLimit: Bool?
    }

    private struct TimelineReadback: Encodable {
        let schemaVersion: Int
        let events: [ChargingTimelineEvent]
    }

    private struct HistoryExport: Encodable {
        let schemaVersion: Int
        let events: [ChargingTimelineEvent]
        let automation: [AutomationExportEntry]
    }

    private struct AutomationExportEntry: Encodable {
        let occurredAt: Date
        let kind: String
        var reason: String? = nil

        init(_ entry: AutomationJournalEntry) {
            occurredAt = entry.occurredAt
            switch entry.event {
            case .refused(let value):
                kind = "refused"
                reason = value.rawValue
            case .commandProposed: kind = "commandProposed"
            case .commandConfirmed: kind = "commandConfirmed"
            case .commandDeclined: kind = "commandDeclined"
            case .commandUncertain: kind = "commandUncertain"
            case .expiredLeaseCleared: kind = "expiredLeaseCleared"
            case .topUpEnding(let value):
                kind = "topUpEnding"
                reason = value.rawValue
            case .topUpFinished(let value):
                kind = "topUpFinished"
                reason = value.rawValue
            case .departureMissed: kind = "departureMissed"
            case .departureSatisfied: kind = "departureSatisfied"
            }
        }
    }

    private let directory: URL
    private let retention: Retention
    private let machineLockURL: URL?
    private let fileManager = FileManager.default

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Plimsoll Local Charging", isDirectory: true)
    }

    public init(directory: URL = LocalChargingStore.defaultDirectory, retention: Retention = Retention()) {
        self.directory = directory
        self.retention = retention
        machineLockURL = nil
    }

    package init(directory: URL, retention: Retention = Retention(), machineLockURL: URL) {
        self.directory = directory
        self.retention = retention
        self.machineLockURL = machineLockURL
    }

    public func presetLimit(_ preset: ChargePreset) throws -> Int? {
        try withArchive { $0.presets[preset.rawValue] }
    }

    @discardableResult
    public func savePreset(_ preset: ChargePreset, limit: Int, status: AppStatus, at now: Date) throws -> Bool {
        guard status.settableLimits(at: now).contains(limit) else { return false }
        try withArchive { $0.presets[preset.rawValue] = limit }
        return true
    }

    public func clearPreset(_ preset: ChargePreset) throws {
        try withArchive { archive in archive.presets[preset.rawValue] = nil }
    }

    // Preparation pins a manual request. Only the app's normal write and readback path may apply it.
    public func preparePreset(_ preset: ChargePreset, status: AppStatus, at now: Date) throws -> ChargePresetRequest? {
        let limits = status.settableLimits(at: now)
        guard !limits.isEmpty, let target = try presetLimit(preset), limits.contains(target) else { return nil }
        return ChargePresetRequest(preset: preset, limit: target)
    }

    public func record(_ status: AppStatus, at now: Date) throws {
        guard let observation = Self.observation(status, at: now) else { return }
        try record(observation, battery: status.batteryPercent, preset: nil, at: now)
    }

    @discardableResult
    public func recordVerifiedPreset(_ request: ChargePresetRequest, result: AppCommandResult,
                                     status: AppStatus, at now: Date) throws -> Bool {
        guard result.result == "applied", result.confirmsSet(request.limit),
              status.native?.currentLimit == request.limit,
              let observation = Self.observation(status, at: now), observation.limit == request.limit else { return false }
        return try record(observation, battery: status.batteryPercent, preset: request.preset, at: now)
    }

    @discardableResult
    private func record(_ observation: Checkpoint, battery: Int?, preset: ChargePreset?, at now: Date) throws -> Bool {
        try withArchive { archive in
            if let cutoff = archive.ignoreSamplesThrough, observation.sampledAt <= cutoff { return false }
            if let previous = archive.checkpoint, observation.sampledAt <= previous.sampledAt { return false }
            archive.events.append(contentsOf: Self.events(from: archive.checkpoint, to: observation, battery: battery, preset: preset))
            // Unknown readings do not invalidate an earlier observation. No elapsed time is inferred.
            archive.checkpoint = Checkpoint(
                sampledAt: observation.sampledAt,
                externalPower: observation.externalPower,
                charging: observation.charging,
                limit: observation.limit ?? archive.checkpoint?.limit,
                aboveLimit: observation.aboveLimit ?? archive.checkpoint?.aboveLimit
            )
            prune(&archive, at: now)
            return true
        }
    }

    public func timeline(at now: Date) throws -> [ChargingTimelineEvent] {
        try withArchive { archive in
            prune(&archive, at: now)
            return archive.events
        }
    }

    public func timelineJSON(at now: Date) throws -> Data {
        let readback = TimelineReadback(schemaVersion: 1, events: try timeline(at: now))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(readback)
    }

    public func history(at now: Date) throws -> [ChargingHistoryRow] {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        var archive = try Self.readExistingArchive(from: directory)
        prune(&archive, at: now)
        let battery = archive.events.map { ChargingHistoryRow(occurredAt: $0.occurredAt, content: .timeline($0)) }
        let automation = (archive.automation?.events ?? []).compactMap { entry -> ChargingHistoryRow? in
            guard let kind = ChargingHistoryRow.Automation(entry.event) else { return nil }
            return ChargingHistoryRow(occurredAt: entry.occurredAt, content: .automation(kind))
        }
        return (battery + automation).reversed().filter { $0.occurredAt <= now }
            .sorted { $0.occurredAt > $1.occurredAt }
    }

    /// Atomic archive replacements allow readers to use a verified existing descriptor
    /// without taking the writer's lock, creating storage, or pruning persisted state.
    public static func exportHistoryJSON(from directory: URL = defaultDirectory, at now: Date) throws -> Data {
        guard geteuid() != 0, now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        let archive = try readExistingArchive(from: directory)
        let oldest = now.addingTimeInterval(-Retention().maximumAge)
        let events = archive.events.filter { $0.occurredAt >= oldest && $0.occurredAt <= now }
        let automation = (archive.automation?.events ?? [])
            .filter { $0.occurredAt >= oldest && $0.occurredAt <= now }
            .map(AutomationExportEntry.init)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(HistoryExport(schemaVersion: 1, events: events, automation: automation))
    }

    /// A read-only view over the last atomic archive. Native writes must read it while holding the machine lock.
    package static func automationRequiresRecovery(from directory: URL = defaultDirectory) throws -> Bool {
        try readExistingArchive(from: directory).automation?.state.requiresRecovery == true
    }

    /// Recovery and presentation only. A pending command from this read must never be dispatched.
    public func automationState() throws -> ChargeAutomation.State? {
        try withArchive { $0.automation?.state }
    }

    /// Returns only a new decision. Its pending state is synchronized to disk before return.
    public func evaluateAutomation(configuration: ChargeAutomation.Configuration, capabilities: ChargeAutomation.Capabilities,
                                   observation: ChargeAutomation.Observation, request: ChargeAutomation.Request = .poll,
                                   now: Date, recordEvents: Bool = true) throws -> ChargeAutomation.Transition {
        try updateAutomation(at: now, recordEvents: recordEvents) { state in
            ChargeAutomation.evaluate(state: state, configuration: configuration, capabilities: capabilities,
                                      observation: observation, request: request, now: now)
        }
    }

    public func resolveAutomation(commandID: ChargeAutomation.Command.ID, outcome: ChargeAutomation.Outcome,
                                  now: Date, recordEvents: Bool = true) throws -> ChargeAutomation.Transition {
        try updateAutomation(at: now, recordEvents: recordEvents) { state in
            ChargeAutomation.resolve(state: state, commandID: commandID, outcome: outcome, now: now)
        }
    }

    public func automationEvents(at now: Date) throws -> [AutomationJournalEntry] {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        return try withArchive { archive in
            prune(&archive, at: now)
            return archive.automation?.events ?? []
        }
    }

    private func updateAutomation(at now: Date, recordEvents: Bool,
                                  _ transitionFor: (ChargeAutomation.State) -> ChargeAutomation.Transition) throws -> ChargeAutomation.Transition {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        do {
            return try ChargingMachineLock.withLock(at: machineLockURL) { lock in
                try withArchive { archive in
                    var journal = archive.automation ?? AutomationJournal()
                    let prior = journal.state
                    let transition = transitionFor(prior)
                    if let command = transition.command {
                        guard prior.pending == nil, !prior.outcomeUncertain,
                              transition.state.pending == command, command.id.namespace == prior.namespace else {
                            throw Failure.invalidState
                        }
                    }
                    journal.state = transition.state
                    if recordEvents && (journal.clearedThrough.map { now > $0 } ?? true) {
                        for event in transition.events where Self.isNew(event, at: now, prior: prior, history: journal.events) {
                            journal.events.append(AutomationJournalEntry(occurredAt: now, event: event))
                        }
                    }
                    archive.automation = journal
                    prune(&archive, at: now)
                    try lock.validate()
                    return transition
                }
            }
        } catch ChargingMachineLock.Failure.busy {
            throw Failure.busy
        } catch ChargingMachineLock.Failure.unavailable {
            throw Failure.storageUnavailable
        }
    }

    private static func isNew(_ event: ChargeAutomation.Event, at now: Date, prior: ChargeAutomation.State,
                              history: [AutomationJournalEntry]) -> Bool {
        if case .commandUncertain = event, prior.outcomeUncertain { return false }
        let deduplicationWindow: TimeInterval
        if case .refused = event { deduplicationWindow = 300 } else { deduplicationWindow = 0 }
        return !history.contains { $0.event == event && abs(now.timeIntervalSince($0.occurredAt)) <= deduplicationWindow }
    }

    public func clearTimeline(at now: Date) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        try withArchive { archive in
            archive.events.removeAll()
            archive.checkpoint = nil
            archive.ignoreSamplesThrough = now
            if var journal = archive.automation {
                journal.events.removeAll()
                journal.clearedThrough = max(now, journal.clearedThrough ?? now)
                archive.automation = journal
            }
        }
    }

    public func resetObservationCheckpoint(at now: Date) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidState }
        try withArchive { archive in
            archive.checkpoint = nil
            archive.ignoreSamplesThrough = max(now, archive.ignoreSamplesThrough ?? now)
        }
    }

    public func clear() throws {
        // Clear all product data through the same serialization boundary as a write.
        try withFileLock {
            guard try readArchive().automation?.state.requiresRecovery != true else { throw Failure.automationRecoveryRequired }
            if unlink(archiveURL.path) != 0 && errno != ENOENT { throw Failure.storageUnavailable }
        }
    }

    private func prune(_ archive: inout Archive, at now: Date) {
        let oldest = now.addingTimeInterval(-retention.maximumAge)
        archive.events = Array(archive.events.filter { $0.occurredAt >= oldest }.suffix(retention.maximumEvents))
        if var journal = archive.automation {
            journal.events = Array(journal.events.filter { $0.occurredAt >= oldest }.suffix(retention.maximumEvents))
            archive.automation = journal
        }
    }

    private static func observation(_ status: AppStatus, at now: Date) -> Checkpoint? {
        guard status.isFresh(at: now), let charging = status.charging,
              status.externalPower || status.onBatteryPower else { return nil }
        // pmset can omit active limit entries on battery without a change to the saved setting.
        let limit = status.externalPower ? observedLimit(in: status) : nil
        let aboveLimit: Bool?
        switch status.state {
        case "aboveLimitNotCharging", "chargingPastLimit":
            aboveLimit = limit.flatMap { cap in
                status.batteryPercent.flatMap { $0 > cap ? true : nil }
            }
        case "noLimitSet":
            aboveLimit = nil
        case "chargingTowardLimit", "holdingAtLimit", "belowHoldNotCharging":
            aboveLimit = limit.flatMap { cap in
                status.batteryPercent.flatMap { $0 <= cap + 2 ? false : nil }
            }
        default:
            aboveLimit = nil
        }
        return Checkpoint(sampledAt: status.sampledAt, externalPower: status.externalPower,
                          charging: charging, limit: limit, aboveLimit: aboveLimit)
    }

    private static func observedLimit(in status: AppStatus) -> Int? {
        status.chargeLimitBelowFull
    }

    private static func events(from previous: Checkpoint?, to next: Checkpoint, battery: Int?,
                               preset: ChargePreset?) -> [ChargingTimelineEvent] {
        func event(_ kind: ChargingTimelineEvent.Kind, previousLimit: Int? = nil, limit: Int? = nil,
                   battery: Int? = nil, preset: ChargePreset? = nil) -> ChargingTimelineEvent {
            ChargingTimelineEvent(occurredAt: next.sampledAt, kind: kind, cause: preset == nil ? .unknown : .manualPreset,
                                  previousLimit: previousLimit, limit: limit, batteryPercent: battery, preset: preset)
        }
        var changes: [ChargingTimelineEvent] = []
        if let previous {
            if previous.externalPower != next.externalPower {
                changes.append(event(next.externalPower ? .powerConnected : .powerDisconnected))
            }
            if previous.charging != next.charging {
                changes.append(event(next.charging ? .chargingStarted : .chargingStopped))
            }
        }
        if let preset {
            changes.append(event(.presetApplied, previousLimit: previous?.limit, limit: next.limit, preset: preset))
        } else if let old = previous?.limit, let new = next.limit, old != new {
            changes.append(event(.limitChanged, previousLimit: old, limit: new))
        }
        if let isAbove = next.aboveLimit, previous?.aboveLimit != isAbove {
            if isAbove || previous?.aboveLimit == true {
                changes.append(event(isAbove ? .aboveLimitObserved : .aboveLimitCleared,
                                     limit: next.limit, battery: battery))
            }
        }
        return changes
    }

    private static let archiveName = "local-charging.json"

    private var archiveURL: URL { directory.appendingPathComponent(Self.archiveName) }

    private func withArchive<Result>(_ update: (inout Archive) throws -> Result) throws -> Result {
        try withFileLock {
            let original = try readArchive()
            var current = original
            let result = try update(&current)
            if current != original {
                try writeArchive(current)
            }
            return result
        }
    }

    private func writeArchive(_ archive: Archive) throws {
        let data = try JSONEncoder().encode(archive)
        guard data.count <= 1_048_576 else { throw Failure.invalidState }
        guard archive.automation != nil else {
            try data.write(to: archiveURL, options: .atomic)
            return
        }
        // Flush the new contents before the atomic replacement, then flush the directory entry.
        let temporary = directory.appendingPathComponent(".local-charging-\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure.storageUnavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? file.close()
            _ = unlink(temporary.path)
        }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard rename(temporary.path, archiveURL.path) == 0 else { throw Failure.storageUnavailable }
        try synchronizeDirectory(directory)
        try synchronizeDirectory(directory.deletingLastPathComponent())
    }

    private func synchronizeDirectory(_ path: URL) throws {
        let descriptor = open(path.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.storageUnavailable }
        defer { _ = close(descriptor) }
        guard fsync(descriptor) == 0 else { throw Failure.storageUnavailable }
    }

    private func readArchive() throws -> Archive { try Self.readArchive(at: archiveURL) }

    private static func readExistingArchive(from directory: URL) throws -> Archive {
        var info = stat()
        if lstat(directory.path, &info) == 0 {
            guard isPrivateDirectory(info) else { throw Failure.storageUnavailable }
            return try readArchive(at: directory.appendingPathComponent(archiveName))
        }
        guard errno == ENOENT else { throw Failure.storageUnavailable }
        return Archive()
    }

    private static func readArchive(at url: URL) throws -> Archive {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            guard errno == ENOENT else { throw Failure.storageUnavailable }
            return Archive()
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_nlink == 1,
              (1...1_048_576).contains(info.st_size),
              let data = try file.read(upToCount: 1_048_577), data.count == Int(info.st_size),
              let archive = try? JSONDecoder().decode(Archive.self, from: data) else { throw Failure.invalidState }
        guard archive.schemaVersion == 1, archive.events.count <= 512,
              archive.automation.map({ $0.events.count <= 512 }) ?? true,
              archive.presets.keys.allSatisfy({ ChargePreset(rawValue: $0) != nil }),
              archive.presets.values.allSatisfy(AppStatus.isAppleLimit) else { throw Failure.invalidState }
        return archive
    }

    private static func isPrivateDirectory(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) &&
            info.st_uid == geteuid() && (info.st_mode & 0o077) == 0
    }

    private func withFileLock<Result>(_ body: () throws -> Result) throws -> Result {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        var directoryInfo = stat()
        guard lstat(directory.path, &directoryInfo) == 0, Self.isPrivateDirectory(directoryInfo) else {
            throw Failure.storageUnavailable
        }
        let file = directory.appendingPathComponent("local-charging.lock")
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure.storageUnavailable }
        defer { _ = close(descriptor) }
        var lockInfo = stat()
        guard fstat(descriptor, &lockInfo) == 0, (lockInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              lockInfo.st_uid == geteuid(), lockInfo.st_nlink == 1 else { throw Failure.storageUnavailable }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw errno == EWOULDBLOCK ? Failure.busy : Failure.storageUnavailable
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
}
