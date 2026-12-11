import AppKit
import PlimsollPresentation
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsNavigation: ObservableObject {
    enum Tab: Hashable { case general, status, presets, history }
    @Published var tab: Tab = .general
}

@MainActor
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var navigation: SettingsNavigation
    let delegate: PlimsollDelegate

    var body: some View {
        TabView(selection: $navigation.tab) {
            general.tabItem { Label("General", systemImage: "gear") }.tag(SettingsNavigation.Tab.general)
            charging.tabItem { Label("Charging", systemImage: "battery.75percent") }.tag(SettingsNavigation.Tab.status)
            presets.tabItem { Label("Presets", systemImage: "slider.horizontal.3") }.tag(SettingsNavigation.Tab.presets)
            history.tabItem { Label("History", systemImage: "clock") }.tag(SettingsNavigation.Tab.history)
        }
        .padding(16)
        .frame(minWidth: 450, minHeight: 295)
        .task { await model.refresh() }
    }

    private var general: some View {
        Form {
            Toggle("Open at Login", isOn: Binding(
                get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                set: { model.setOpenAtLogin($0) }
            ))
            if model.loginStatus == .requiresApproval || model.loginFailed {
                Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
            Toggle("Show Percentage in Menu Bar", isOn: Binding(
                get: { model.showPercent }, set: { model.setShowPercent($0) }
            ))
            Toggle("Use Hardware Battery Percentage", isOn: Binding(
                get: { model.hardwarePercent }, set: { model.setHardwarePercent($0) }
            ))
            Text("macOS shows a rounded figure. The hardware figure can differ by a few points.")
                .foregroundStyle(.secondary)
            if !model.writesApproved {
                Button("Check This Mac") { delegate.showSetup() }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.readLoginStatus() }
    }

    private var charging: some View {
        Form {
            Section {
                LabeledContent("Charge limit") {
                    let available = Set(model.settableLimits)
                    LimitSegments(values: AppModel.chargeLimitChoices, current: model.status?.native?.currentLimit,
                                  enabled: model.writesApproved ? available : [],
                                  availability: model.chargeLimitAvailability) { value in
                        Task { await model.setLimit(value) }
                    }
                    .frame(height: 22)
                    .disabled(!model.writesApproved || available.isEmpty)
                }
                Text("Plimsoll asks macOS to stop charging at this level.").foregroundStyle(.secondary)
                Button("Open Battery Settings…") { model.openBatterySettings() }
            }
            ChargingRuleRows(controls: model.automation) { Task { await model.refresh() } }
            Section { statusRows }
            Section { restoreRows }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var statusRows: some View {
            LabeledContent("Battery", value: batteryLine)
            LabeledContent("Limit", value: limitLine)
            LabeledContent("Power", value: powerLine)
            if let temperature = model.status?.temperatureCelsius {
                LabeledContent("Temperature", value: "\(temperature.formatted(.number.precision(.fractionLength(0...1)))) °C")
            }
            if let health = model.status?.healthPercent { LabeledContent("Health", value: "\(health)% of design capacity") }
            if let cycles = model.status?.cycleCount { LabeledContent("Cycles", value: String(cycles)) }
            if let device = model.deviceLine { LabeledContent("This Mac", value: device) }
            if ["ready", "unplugged", "conflict", "externalChange"].contains(model.status?.native?.state ?? "") {
                LabeledContent("Limit changes", value: "Tested on this Mac")
            } else if model.status?.native?.state == "unsupported" {
                LabeledContent("Limit changes", value: "Not tested on this Mac: status only")
            }
            if let time = model.status?.sampledAt {
                LabeledContent("Last check") { Text(time, style: .relative) }
            }
            HStack {
                Button("Copy Status") { Task { await model.copyStatus() } }
                Button("Save Doctor Report…") { delegate.saveDoctor() }
                    .disabled(model.doctorIsRunning)
            }
            Text("Leaves out serial number, hardware UUID, user name, computer name and home folder. Read it before you share it.")
                .foregroundStyle(.secondary)
            if model.doctorIsRunning { ProgressView() }
            if model.doctorSaveFailed { Button("Try Again") { delegate.saveDoctor() } }
            if model.statusCopyFailed {
                Button("Try Again") { Task { await model.copyStatus() } }
            }
    }

    private var batteryLine: String {
        guard let status = model.status, let displayed = status.displayedPercent ?? status.batteryPercent else {
            return "Unavailable"
        }
        if let hardware = status.hardwarePercent, status.displayedPercent != nil {
            return "\(displayed)% (hardware \(hardware)%)"
        }
        return "\(displayed)%"
    }

    private var limitLine: String {
        guard let status = model.status else { return "Unavailable" }
        if let limit = status.native?.currentLimit, limit != 100 { return "\(limit)%, confirmed by macOS in two places" }
        if let limit = status.limit, limit != 100 { return "\(limit)%, confirmed by macOS" }
        return status.state == "noLimitSet" ? "No limit" : "Unavailable"
    }

    private var powerLine: String {
        guard let status = model.status, let charging = status.charging else { return "Unavailable" }
        guard status.externalPower else { return "On battery" }
        if let watts = status.adapterWatts { return "\(watts) W adapter, \(charging ? "charging" : "not charging")" }
        return charging ? "Plugged in, charging" : "Plugged in, not charging"
    }

    @ViewBuilder private var restoreRows: some View {
            if let original = model.status?.native?.originalLimit, let owned = model.status?.native?.ownedLimit {
                Text("Plimsoll changed your limit from \(original)% to \(owned)%.")
            } else if model.status?.native?.hasRecoveryRecord == false {
                Text("Plimsoll hasn’t changed your limit.")
            }
            Button("Restore Previous Setting…") { delegate.confirmRestore(quit: false) }
                .disabled(!model.canRestore)
            Button("Remove Plimsoll…") { delegate.confirmRemove() }
                .disabled(!model.canRemove)
            if model.operation == .restoring || model.operation == .removing { ProgressView() }
            if model.writeNotice == .checkRequired || model.writeNotice == .removeUnconfirmed {
                if let detail = model.statusDetail { Text(detail) }
                Button("Check Again") { Task { await model.refresh(reconcile: true) } }
            } else if model.writeNotice == .removeLoginFailed {
                Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
            } else if let detail = model.statusDetail, model.writeNotice != nil {
                Text(detail).foregroundStyle(.secondary)
            }
    }

    private var presets: some View {
        Form {
            presetPicker(.dock, title: "Dock")
            presetPicker(.travel, title: "Travel")
            DepartureRuleRows(controls: model.automation)
            Text("Presets change only when you choose one, unless you turn on rules.")
                .foregroundStyle(.secondary)
            if model.localStoreUnavailable {
                Text("Plimsoll couldn't check this. Try again.")
                Button("Check Again") { Task { await model.refresh() } }
            }
        }
        .formStyle(.grouped)
    }

    private func presetPicker(_ preset: ChargePreset, title: String) -> some View {
        let options = model.writesApproved ? model.advertisedLimits : []
        let saved = model.presetLimit(preset)
        let choices = Array(Set(options + (saved.map { [$0] } ?? []))).sorted()
        return Picker(title, selection: Binding<Int?>(
            get: { model.presetLimit(preset) },
            set: { value in Task { await model.savePreset(preset, limit: value) } }
        )) {
            Text(saved == nil ? "Choose your limit" : "Clear saved limit").tag(nil as Int?)
            ForEach(choices, id: \.self) { value in
                Text("\(value)%").tag(Optional(value)).disabled(!options.contains(value))
            }
        }
        .disabled(model.operation != nil || (saved == nil && options.isEmpty))
    }

    @State private var confirmsDeleteHistory = false

    private var history: some View {
        Form {
            Toggle("Keep charging history", isOn: Binding(
                get: { model.keepChargingHistory },
                set: { value in Task { await model.setHistoryEnabled(value) } }
            ))
            Text("Stored only on this Mac. Plimsoll keeps recent events and sends nothing anywhere.")
                .foregroundStyle(.secondary)
            Button("Delete History…") { confirmsDeleteHistory = true }
            if model.localStoreUnavailable {
                Text("Plimsoll couldn't check this. Try again.")
                Button("Check Again") { Task { await model.refresh() } }
            } else if !model.keepChargingHistory {
                Text("History is off.")
            } else if model.history.isEmpty {
                Text("No events yet.")
            } else {
                ForEach(Array(model.history.enumerated()), id: \.offset) { _, event in
                    LabeledContent {
                        switch event.content {
                        case .timeline(let observation): timelineLabel(observation)
                        case .automation(let automation): automationLabel(automation)
                        }
                    } label: {
                        Text(event.occurredAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete all charging history? This can't be undone.",
                            isPresented: $confirmsDeleteHistory, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.deleteHistory() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func timelineLabel(_ event: ChargingTimelineEvent) -> some View {
        switch event.kind {
        case .powerConnected: Text("Plugged in")
        case .powerDisconnected: Text("Unplugged")
        case .chargingStarted: Text("Charging")
        case .chargingStopped: Text("Paused")
        case .presetApplied:
            Text(event.preset == .dock ? "Dock preset applied" : "Travel preset applied")
        case .limitChanged:
            Text("Charge limit")
            if let before = event.previousLimit, let after = event.limit { Text("\(before)% → \(after)%") }
        case .aboveLimitObserved:
            if let percent = event.batteryPercent { Text("Above your limit: \(percent)%") }
        case .aboveLimitCleared: Text("Charge limit")
        }
    }

    @ViewBuilder private func automationLabel(_ event: ChargingHistoryRow.Automation) -> some View {
        switch event {
        case .refused: Text("Automation declined this request")
        case .commandConfirmed: Text("Change confirmed by macOS")
        case .commandDeclined: Text("Not applied and nothing changed")
        case .commandUncertain: Text("Outcome could not be confirmed")
        case .expiredLeaseCleared: Text("Unconfirmed charging change expired, not in effect now")
        case .topUpEnding: Text("Top-up ending and limit not restored yet")
        case .topUpFinished: Text("Top-up done and saved limit verified")
        case .departureMissed: Text("Departure goal was not met")
        case .departureSatisfied: Text("Departure check: battery at 100%")
        }
    }
}

@MainActor
struct DoctorView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if model.doctorIsRunning {
                ProgressView()
            } else if let report = model.doctorOutput {
                ScrollView([.vertical, .horizontal]) {
                    Text(report).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Button("Try Again") { Task { await model.runDoctor() } }
            }
        }
        .padding()
        .frame(minWidth: 510, minHeight: 330)
    }
}
