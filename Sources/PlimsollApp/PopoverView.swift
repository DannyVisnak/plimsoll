import AppKit
import PlimsollPresentation
import SwiftUI

@MainActor
struct PopoverView: View {
    @ObservedObject var model: AppModel
    let delegate: PlimsollDelegate

    var body: some View {
        let values = [80, 85, 90, 95, 100]
        let available = Set(model.settableLimits)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Plimsoll").font(.headline)
                Spacer()
                if let percent = model.currentPercent {
                    Text(percent).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 5) {
                Image(nsImage: menuMark(model.iconState)).accessibilityHidden(true)
                Text(model.stateLine)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.stateLine)
            }
            if let detail = model.statusDetail {
                Text(detail).foregroundStyle(.secondary).font(.subheadline).lineLimit(2).help(detail)
            }
            if model.writesApproved {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Charge limit")
                    LimitSegments(values: values, current: model.status?.native?.currentLimit, enabled: available) { target in
                        Task { await model.setLimit(target) }
                    }
                    .frame(height: 22)
                    .disabled(model.settableLimits.isEmpty)
                    if case .setting = model.operation { ProgressView().controlSize(.small) }
                }
            } else if !model.setupCompleted || (!model.writesApproved && !model.settableLimits.isEmpty) {
                Button("Check This Mac") { delegate.showSetup() }
            }
            HStack {
                Button {
                    Task { await model.applyPreset(.dock) }
                } label: {
                    if model.activePreset == .dock { Label("Dock", systemImage: "checkmark") }
                    else { Text("Dock") }
                }
                .disabled(!model.writesApproved || !available.contains(model.dockLimit ?? -1))
                Button {
                    Task { await model.applyPreset(.travel) }
                } label: {
                    if model.activePreset == .travel { Label("Travel", systemImage: "checkmark") }
                    else { Text("Travel") }
                }
                .disabled(!model.writesApproved || !available.contains(model.travelLimit ?? -1))
            }
            TopUpControl(controls: model.automation, manualOperationInProgress: model.operation != nil)
            if model.writeNotice == .checkRequired || ["busy", "conflict"].contains(model.status?.native?.state ?? "") {
                Button("Check Again") { Task { await model.refresh(reconcile: true) } }
            }
            Divider()
            HStack {
                Button(model.status?.native?.state == "unsupported" ? "What does this mean?" : "Details…") {
                    delegate.showSettings(.status)
                }
                    .buttonStyle(.link)
                Spacer()
                Menu {
                    Button("Settings…") { delegate.showSettings(.general) }
                    Button("Run Doctor…") { delegate.showDoctor() }
                    Button("Open Battery Settings…") { model.openBatterySettings() }
                    Button("Restore and Quit…") { delegate.confirmRestore(quit: true) }
                        .disabled(!model.canRestore)
                    Button("Quit Plimsoll") { delegate.confirmQuit() }
                        .disabled(model.operation != nil)
                } label: {
                    Image(systemName: "gearshape")
                }
                .fixedSize()
                .accessibilityLabel("Settings…")
            }
        }
        .padding(12)
        .frame(width: 280)
        .task { await model.refresh() }
    }
}

@MainActor
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: menuMark(model.iconState))
            if model.showPercent, let percent = model.currentPercent { Text(percent).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Plimsoll, \(model.stateLine)")
    }
}

@MainActor
struct LimitSegments: NSViewRepresentable {
    let values: [Int]
    let current: Int?
    var enabled: Set<Int>? = nil
    let onCommit: (Int) -> Void

    @MainActor
    final class Coordinator: NSObject {
        var control: LimitSegments
        init(_ control: LimitSegments) { self.control = control }

        @objc func changed(_ sender: NSSegmentedControl) {
            let segment = sender.selectedSegment
            sender.selectedSegment = control.selectedSegment
            guard control.values.indices.contains(segment) else { return }
            let target = control.values[segment]
            guard control.enabled?.contains(target) != false else { return }
            control.onCommit(target)
        }
    }

    private var selectedSegment: Int {
        guard let current, current != 100 || enabled?.contains(100) == true else { return -1 }
        return values.firstIndex(of: current) ?? -1
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: values.map { "\($0)%" }, trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:))
        )
        control.setAccessibilityLabel("Charge limit")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        if context.coordinator.control.values != values {
            control.segmentCount = values.count
            for (index, value) in values.enumerated() {
                control.setLabel("\(value)%", forSegment: index)
            }
        }
        context.coordinator.control = self
        control.selectedSegment = selectedSegment
        control.isEnabled = context.environment.isEnabled
        for (index, value) in values.enumerated() {
            control.setEnabled(enabled?.contains(value) ?? true, forSegment: index)
        }
        control.setAccessibilityValue(current.map { "\($0) percent" })
    }
}
