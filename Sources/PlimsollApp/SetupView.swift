import AppKit
import SwiftUI

@MainActor
struct SetupView: View {
    enum Step: Int { case welcome = 1, check, risk, choose }

    @ObservedObject var model: AppModel
    let delegate: PlimsollDelegate
    @State private var step = Step.welcome
    @State private var selected = 80
    @State private var confirmed: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if confirmed == nil {
                Text("Step \(step.rawValue) of 4").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                if let confirmed { done(confirmed) }
                else {
                    switch step {
                    case .welcome: welcome
                    case .check: check
                    case .risk: risk
                    case .choose: choose
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(22)
        .frame(width: 480, height: 420)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Plimsoll sets the charge limit that macOS already has.")
            Text("In this version you can choose 80% or 90%, and Plimsoll reads the result back from macOS before it says it worked.")
            Text("First it checks this Mac. The check only reads; it changes nothing.")
            Spacer()
            HStack {
                Spacer()
                Button("Check This Mac") {
                    step = .check
                    Task { await model.refresh() }
                }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var check: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("This Mac")
            if let device = model.deviceLine { Text(device) }
            if eligible {
                Text("✓ Changing the limit has been tested on this model and macOS build.")
                if let value = model.status?.native?.currentLimit { Text("✓ macOS reports a charge limit of \(value)%.") }
                Text("✓ No other charge tool found.")
            } else {
                Text(model.stateLine).font(.headline)
                if model.status?.native?.state == "unsupported" {
                    Text("Plimsoll has only been tested changing the limit on a MacBook Air with M4 (Mac16,13) running macOS 27.0 (26A428). This Mac is different, so Plimsoll will show battery status but won’t change the limit.")
                    Text("You can still use the built-in limit in System Settings > Battery > ⓘ next to Charging.")
                    Text("A Doctor report from this Mac helps get it tested: Settings > Status > Save Doctor Report…")
                } else if let tool = model.status?.conflictingApps.first {
                    Text("Two tools changing the same limit will fight. Quit or remove \(tool) first, then check again.")
                } else if let detail = model.statusDetail {
                    Text(detail)
                }
            }
            Spacer()
            HStack {
                back(to: .welcome)
                Spacer()
                if eligible {
                    Button("Continue") { step = .risk }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Quit") { delegate.confirmQuit() }
                    if model.status?.native?.state == "conflict" || model.status?.native?.state == "unplugged" {
                        Button("Check Again") { Task { await model.refresh(reconcile: true) } }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Use for Status Only") {
                            model.startStatusOnly()
                            delegate.closeSetup()
                        }.keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }

    private var risk: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Before you start")
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Plimsoll changes one macOS setting: the charge limit in System Settings > Battery. It does not write to the battery controller. Please know:")
                    Text("**Two values only.** This version offers 80% and 90%. Nothing below 80%, and no one-time charge to full.")
                    Text("**Plug in to change it.** Plimsoll only changes the limit while the charger is connected.")
                    Text("**macOS can charge past your limit.** It sometimes charges to 100%, possibly to recalibrate. Plimsoll shows it when it happens; it can’t stop it.")
                    Text("**Plimsoll checks while it’s open.** It doesn’t run in the background after you quit it.")
                    Text("**Updates can break things.** If a macOS update changes how the limit behaves, Plimsoll stops making changes and says so.")
                    Text("**You can always undo it by hand.** System Settings > Battery > ⓘ next to Charging > Charge Limit.")
                    Text("**No battery-life promise, no warranty.** Plimsoll is free, open-source software provided as is under the MIT licence.")
                }
            }
            HStack {
                back(to: .check)
                Spacer()
                Button("I Understand, Continue") { selected = model.settableLimits.first ?? 80; step = .choose }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!eligible)
            }
        }
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Choose your limit")
            Text("80% or 90%. You can switch between them from the menu bar while the charger is connected.")
            HStack {
                Text("Charge limit")
                Spacer()
                Text("\(selected)%").monospacedDigit()
            }
            LimitSegments(current: selected) { selected = $0 }
                .frame(height: 22)
                .disabled(!eligible)
            if case .setting(let value) = model.operation {
                Text("Setting \(value)% and checking with macOS…")
                ProgressView()
            } else if model.writeNotice == .checkRequired {
                Text("Couldn’t confirm the limit")
                Button("Check Again") { Task { await model.refresh(reconcile: true) } }
            } else if case .setFailed(let requested, let reported) = model.writeNotice {
                Text("Couldn’t confirm the limit")
                if let reported { Text("Plimsoll asked for \(requested)%, but macOS reports \(reported)%. Nothing else was changed.") }
                Button("Run Doctor…") { delegate.showDoctor() }
            } else if !eligible {
                Text(model.status?.externalPower == false ? "Connect the charger to continue." : model.stateLine)
            }
            Spacer()
            HStack {
                back(to: .risk)
                Spacer()
                Button("Set \(selected)%") {
                    let requested = selected
                    Task {
                        if await model.setLimit(requested, duringSetup: true) { confirmed = requested }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!eligible)
            }
        }
    }

    private func done(_ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Limit set and confirmed")
            Text("macOS reports a charge limit of \(value)%, in both places Plimsoll checks. Plimsoll lives in your menu bar.")
            Text("To undo: Plimsoll menu > gear > Restore and Quit. Or by hand: System Settings > Battery > ⓘ next to Charging > Charge Limit.")
            Spacer()
            HStack {
                Spacer()
                Button("Done") { delegate.closeSetup() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var eligible: Bool { model.settableLimits == [80, 90] }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2).bold()
    }

    private func back(to destination: Step) -> some View {
        Button("Back") { step = destination }.disabled(model.operation != nil)
    }
}
