import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsNavigation: ObservableObject {
    enum Tab: Hashable { case general, status, restore }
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
            status.tabItem { Label("Status", systemImage: "info.circle") }.tag(SettingsNavigation.Tab.status)
            restore.tabItem { Label("Restore", systemImage: "arrow.uturn.backward") }.tag(SettingsNavigation.Tab.restore)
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

    private var status: some View {
        Form {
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
        .formStyle(.grouped)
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

    private var restore: some View {
        Form {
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
        .formStyle(.grouped)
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
