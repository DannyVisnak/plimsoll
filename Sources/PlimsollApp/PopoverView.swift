import AppKit
import PlimsollPresentation
import SwiftUI

@MainActor
struct PopoverView: View {
    @ObservedObject var model: AppModel
    let delegate: PlimsollDelegate

    var body: some View {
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
            if shouldShowControl {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Charge limit")
                    LimitSegments(current: model.status?.native?.currentLimit, onCommit: { target in
                        Task { await model.setLimit(target) }
                    })
                    .frame(height: 22)
                    .disabled(model.settableLimits != [80, 90])
                    if case .setting = model.operation { ProgressView().controlSize(.small) }
                    Text("This version offers 80% and 90% only.")
                        .foregroundStyle(.secondary).font(.subheadline)
                }
            } else if !model.setupCompleted || (!model.writesApproved && model.settableLimits == [80, 90]) {
                Button("Check This Mac") { delegate.showSetup() }
            }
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

    private var shouldShowControl: Bool {
        guard model.writesApproved else { return false }
        switch model.status?.native?.state {
        case "ready", "unplugged", "busy", "conflict", "externalChange", "recoveryRequired": return true
        default: return model.operation != nil
        }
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
    let current: Int?
    let onCommit: (Int) -> Void

    @MainActor
    final class Coordinator: NSObject {
        var control: LimitSegments
        init(_ control: LimitSegments) { self.control = control }

        @objc func changed(_ sender: NSSegmentedControl) {
            let segment = sender.selectedSegment
            sender.selectedSegment = control.selectedSegment
            if segment == 0 { control.onCommit(80) }
            if segment == 1 { control.onCommit(90) }
        }
    }

    private var selectedSegment: Int {
        switch current {
        case 80: return 0
        case 90: return 1
        default: return -1
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: ["80%", "90%"], trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.changed(_:))
        )
        control.setAccessibilityLabel("Charge limit")
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.control = self
        control.selectedSegment = selectedSegment
        control.isEnabled = context.environment.isEnabled
        control.setAccessibilityValue(current.map { "\($0) percent" })
    }
}
