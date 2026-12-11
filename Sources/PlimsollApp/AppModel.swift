import AppKit
import Foundation
import PlimsollPresentation
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum Operation: Equatable {
        case setting(Int)
        case restoring
        case removing
    }

    enum WriteNotice: Equatable {
        case setFailed(Int, Int?)
        case setConfirmed(Int)
        case checkRequired
        case restoreFailed
        case removeUnconfirmed
        case removeLoginFailed
        case restored(Int)
    }

    @Published private(set) var status: AppStatus?
    @Published private(set) var operation: Operation?
    @Published private(set) var writeNotice: WriteNotice?
    @Published private(set) var showPercent: Bool
    @Published private(set) var hardwarePercent: Bool
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var loginFailed = false
    @Published private(set) var setupCompleted: Bool
    @Published private(set) var writesApproved: Bool
    @Published private(set) var doctorOutput: String?
    @Published private(set) var doctorIsRunning = false
    @Published private(set) var statusCopyFailed = false
    @Published private(set) var doctorSaveFailed = false
    @Published private(set) var dockLimit: Int?
    @Published private(set) var travelLimit: Int?
    @Published private(set) var activePreset: ChargePreset?
    @Published private(set) var history: [ChargingHistoryRow] = []
    @Published private(set) var keepChargingHistory: Bool
    @Published private(set) var localStoreUnavailable = false


    private let client: any PlimsollClient
    private let defaults: UserDefaults
    private let localStore: LocalChargingStore
    let automation: AutomationControls
    private var loadedPresets = false
    private var historyRevision = 0
    private var statusRead: Task<AppStatus?, Never>?
    private var confirmationID = UUID()
    private var skipQuitConfirmation: Bool

    init(
        client: any PlimsollClient = BundledPlimsoll(),
        defaults: UserDefaults = .standard,
        localStore: LocalChargingStore = LocalChargingStore(),
        automationAdapter: (any VerifiedAutomationAdapter)? = nil
    ) {
        self.client = client
        self.defaults = defaults
        self.localStore = localStore
        automation = AutomationControls(store: localStore, defaults: defaults, adapter: automationAdapter)
        keepChargingHistory = defaults.object(forKey: "keepChargingHistory") as? Bool ?? true
        showPercent = defaults.bool(forKey: "showPercent")
        hardwarePercent = defaults.bool(forKey: "hardwarePercent")
        setupCompleted = defaults.bool(forKey: "setupCompleted")
        writesApproved = defaults.bool(forKey: "writesApproved")
        skipQuitConfirmation = defaults.bool(forKey: "skipQuitConfirmation")
    }

    var currentPercent: String? {
        let preferred = hardwarePercent ? status?.hardwarePercent : status?.displayedPercent
        return (preferred ?? status?.batteryPercent).map { "\($0)%" }
    }

    var shouldConfirmQuit: Bool {
        !skipQuitConfirmation && (status?.statusLimitForQuit != nil || status?.native?.hasRecoveryRecord == true)
    }

    var advertisedLimits: [Int] { status?.settableLimits(at: Date()) ?? [] }

    static let chargeLimitChoices = [80, 85, 90, 95, 100]

    var chargeLimitAvailability: [Int: AppStatus.ChargeLimitAvailability] {
        let now = Date()
        return Dictionary(uniqueKeysWithValues: Self.chargeLimitChoices.map { limit in
            (limit, status?.chargeLimitAvailability(limit, at: now) ?? .unknown)
        })
    }

    var settableLimits: [Int] {
        guard operation == nil, writeNotice != .checkRequired, automation.canChangeLimit else { return [] }
        return advertisedLimits
    }

    var restoreConfirmation: AppStatus.RestoreConfirmation? {
        guard operation == nil, writeNotice != .checkRequired, automation.canChangeLimit else { return nil }
        return status?.restoreConfirmation(at: Date())
    }

    var canRestore: Bool { restoreConfirmation != nil }

    var removalConfirmation: AppStatus.RemovalConfirmation? {
        guard operation == nil, writeNotice != .checkRequired, writeNotice != .removeUnconfirmed, automation.canChangeLimit else { return nil }
        return status?.removalConfirmation(at: Date())
    }

    var canRemove: Bool { removalConfirmation != nil }

    func startStatusOnly() {
        setupCompleted = true
        defaults.set(true, forKey: "setupCompleted")
    }

    func refresh(reconcile: Bool = false) async {
        guard operation == nil else { return }
        let next = await readStatus()
        guard operation == nil else { return }
        let stable = ["ready", "recoveryRequired"].contains(next?.native?.state ?? "") && next?.native?.currentLimit != nil
        let canReconcileRemoval = writeNotice == .removeUnconfirmed && next?.removalConfirmation(at: Date()) != nil
        if reconcile && (stable || canReconcileRemoval) { writeNotice = nil }
        status = next
        if let activePreset, next?.native?.currentLimit != presetLimit(activePreset) { self.activePreset = nil }
        if !loadedPresets { await loadPresets() }
        let historyReady = await recordHistory(next, reload: false)
        if operation == nil { await automation.observe(next, writesApproved: writesApproved, keepHistory: keepChargingHistory) }
        if historyReady { await reloadHistory() }
    }

    private func readStatus() async -> AppStatus? {
        if let statusRead { return await statusRead.value }
        let pending = Task { [client] in try? await client.status() }
        statusRead = pending
        let next = await pending.value
        statusRead = nil
        return next
    }

    @discardableResult
    func setLimit(
        _ percent: Int, duringSetup: Bool = false, preset: ChargePresetRequest? = nil
    ) async -> Bool {
        guard (duringSetup || writesApproved), settableLimits.contains(percent) else { return false }
        operation = .setting(percent)
        writeNotice = nil
        let verified = await readStatus()
        guard verified?.settableLimits(at: Date()).contains(percent) == true else {
            status = verified
            operation = nil
            writeNotice = .setFailed(percent, verified?.native?.currentLimit)
            return false
        }
        let result = try? await client.setLimit(percent)
        let next = try? await client.status()
        status = next
        await recordHistory(next, preset: preset, result: result)
        operation = nil
        let confirmed = result?.confirmsSet(percent) == true && status?.native?.currentLimit == percent
        guard confirmed else {
            writeNotice = (result == nil || result?.result == "notConfirmed" || result?.confirmsSet(percent) == true)
                ? .checkRequired : .setFailed(percent, status?.native?.currentLimit)
            return false
        }
        activePreset = preset?.preset
        let confirmation = UUID()
        confirmationID = confirmation
        writeNotice = .setConfirmed(percent)
        Task {
            try? await Task.sleep(for: .seconds(3))
            if confirmationID == confirmation, writeNotice == .setConfirmed(percent) { writeNotice = nil }
        }
        if duringSetup {
            writesApproved = true
            defaults.set(true, forKey: "writesApproved")
            startStatusOnly()
        }
        return true
    }

    @discardableResult
    func restore(_ approval: AppStatus.RestoreConfirmation) async -> Bool {
        guard operation == nil, writeNotice != .checkRequired, automation.canChangeLimit else { return false }
        operation = .restoring
        defer { operation = nil }
        writeNotice = nil
        let verified = await statusAfterApproval()
        guard verified?.restoreConfirmation(at: Date()) == approval else {
            status = verified
            writeNotice = .restoreFailed
            return false
        }
        let result = try? await client.restore(revision: approval.revision)
        let next = try? await client.status()
        status = next
        guard result?.confirmsRestore(original: approval.originalLimit, status: next) == true else {
            writeNotice = (result == nil || result?.result == "notConfirmed") ? .checkRequired : .restoreFailed
            return false
        }
        activePreset = nil
        writeNotice = .restored(approval.originalLimit)
        await recordHistory(next)
        return true
    }

    func remove(_ approval: AppStatus.RemovalConfirmation) async -> Bool {
        guard operation == nil, writeNotice != .checkRequired, writeNotice != .removeUnconfirmed, automation.canChangeLimit else { return false }
        operation = .removing
        defer { operation = nil }
        writeNotice = nil
        let verified = await statusAfterApproval()
        status = verified
        guard verified?.removalConfirmation(at: Date()) == approval else {
            writeNotice = .removeUnconfirmed
            return false
        }
        if case .restore(let recovery) = approval {
            let result = try? await client.uninstall(revision: recovery.revision)
            let next = try? await client.status()
            status = next
            guard result?.confirmsRestore(original: recovery.originalLimit, status: next) == true else {
                writeNotice = .removeUnconfirmed
                return false
            }
        }
        readLoginStatus()
        if loginStatus == .enabled || loginStatus == .requiresApproval {
            setOpenAtLogin(false)
            guard !loginFailed, loginStatus != .enabled, loginStatus != .requiresApproval else {
                writeNotice = .removeLoginFailed
                return false
            }
        }
        do {
            try await localStore.clear()
        } catch {
            writeNotice = .removeUnconfirmed
            return false
        }
        let ownKeys = ["showPercent", "hardwarePercent", "setupCompleted", "writesApproved",
                       "skipQuitConfirmation", "keepChargingHistory", "chargeSuite.hold", "chargeSuite.heat",
                       "chargeSuite.lower", "chargeSuite.heatThreshold", "chargeSuite.departure"]
        for key in ownKeys { defaults.removeObject(forKey: key) }
        return true
    }

    func presetLimit(_ preset: ChargePreset) -> Int? {
        switch preset {
        case .dock: return dockLimit
        case .travel: return travelLimit
        }
    }

    private func loadPresets() async {
        do {
            dockLimit = try await localStore.presetLimit(.dock)
            travelLimit = try await localStore.presetLimit(.travel)
            loadedPresets = true
            localStoreUnavailable = false
        } catch {
            localStoreUnavailable = true
        }
    }

    func savePreset(_ preset: ChargePreset, limit: Int?) async {
        guard operation == nil else { return }
        do {
            if let limit {
                guard writesApproved, let status,
                      try await localStore.savePreset(preset, limit: limit, status: status, at: Date()) else { return }
            } else {
                try await localStore.clearPreset(preset)
            }
            await loadPresets()
            if activePreset == preset, limit == nil || self.status?.native?.currentLimit != limit {
                activePreset = nil
            }
        } catch {
            localStoreUnavailable = true
        }
    }

    func applyPreset(_ preset: ChargePreset) async {
        guard writesApproved, operation == nil, let status else { return }
        do {
            guard let request = try await localStore.preparePreset(preset, status: status, at: Date()) else { return }
            await setLimit(request.limit, preset: request)
        } catch {
            localStoreUnavailable = true
        }
    }

    func setHistoryEnabled(_ enabled: Bool) async {
        guard keepChargingHistory != enabled else { return }
        historyRevision &+= 1
        let revision = historyRevision
        // Disabling takes effect before waiting on any older sample.
        if !enabled {
            keepChargingHistory = false
            defaults.set(false, forKey: "keepChargingHistory")
            history = []
        }
        do {
            try await localStore.resetObservationCheckpoint(at: Date())
            guard historyRevision == revision else { return }
            keepChargingHistory = enabled
            defaults.set(enabled, forKey: "keepChargingHistory")
            if enabled {
                let restoredHistory = try await localStore.history(at: Date())
                guard historyRevision == revision, keepChargingHistory else { return }
                history = restoredHistory
            }
            localStoreUnavailable = false
        } catch {
            localStoreUnavailable = true
        }
    }

    func deleteHistory() async {
        historyRevision &+= 1
        do {
            try await localStore.clearTimeline(at: Date())
            history = []
            localStoreUnavailable = false
        } catch {
            localStoreUnavailable = true
        }
    }

    @discardableResult
    private func recordHistory(
        _ sample: AppStatus?, preset: ChargePresetRequest? = nil, result: AppCommandResult? = nil,
        reload: Bool = true
    ) async -> Bool {
        guard keepChargingHistory, let sample else { return true }
        let revision = historyRevision
        do {
            let time = Date()
            var recordedPreset = false
            if let preset, let result {
                recordedPreset = try await localStore.recordVerifiedPreset(preset, result: result, status: sample, at: time)
            }
            if !recordedPreset { try await localStore.record(sample, at: time) }
            guard revision == historyRevision else { return false }
            if reload { await reloadHistory() }
            return true
        } catch {
            if revision == historyRevision { localStoreUnavailable = true }
            return false
        }
    }

    private func reloadHistory() async {
        guard keepChargingHistory else { return }
        let revision = historyRevision
        do {
            let recorded = try await localStore.history(at: Date())
            guard keepChargingHistory, revision == historyRevision else { return }
            history = recorded
            localStoreUnavailable = false
        } catch {
            if revision == historyRevision { localStoreUnavailable = true }
        }
    }

    private func statusAfterApproval() async -> AppStatus? {
        if let statusRead { _ = await statusRead.value }
        return try? await client.status()
    }

    func openBatterySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func copyStatus() async {
        guard let statusText = try? await client.statusText() else {
            statusCopyFailed = true
            return
        }
        NSPasteboard.general.clearContents()
        statusCopyFailed = !NSPasteboard.general.setString(statusText, forType: .string)
    }

    func runDoctor() async {
        guard !doctorIsRunning else { return }
        doctorIsRunning = true
        doctorOutput = nil
        doctorOutput = try? await client.doctorText()
        doctorIsRunning = false
    }

    func saveDoctor(to url: URL) async {
        guard !doctorIsRunning else { return }
        doctorIsRunning = true
        doctorSaveFailed = false
        defer { doctorIsRunning = false }
        do {
            let report = try await client.doctorText()
            try report.write(to: url, atomically: true, encoding: .utf8)
        } catch { doctorSaveFailed = true }
    }

    func setShowPercent(_ value: Bool) {
        showPercent = value
        defaults.set(value, forKey: "showPercent")
    }

    func setHardwarePercent(_ value: Bool) {
        hardwarePercent = value
        defaults.set(value, forKey: "hardwarePercent")
    }

    func setSkipQuitConfirmation(_ value: Bool) {
        skipQuitConfirmation = value
        defaults.set(value, forKey: "skipQuitConfirmation")
    }

    func readLoginStatus() {
        loginStatus = SMAppService.mainApp.status
    }

    func setOpenAtLogin(_ value: Bool) {
        loginFailed = false
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { loginFailed = true }
        readLoginStatus()
    }
}

extension AppStatus {
    var statusLimitForQuit: Int? {
        guard let value = native?.currentLimit ?? limit, value < 100 else { return nil }
        return value
    }
}
