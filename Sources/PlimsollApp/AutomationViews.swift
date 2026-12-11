import SwiftUI

@MainActor
struct TopUpControl: View {
    @ObservedObject var controls: AutomationControls
    let manualOperationInProgress: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let active = controls.state?.topUp {
                Text("Charging to 100%")
                Button("Return to \(active.baseline)%") { Task { await controls.cancelTopUp() } }
                    .disabled(manualOperationInProgress || controls.isApplying || controls.checkRequired)
            } else {
                Button("Charge to Full Once") { Task { await controls.startTopUp() } }
                    .disabled(manualOperationInProgress || !controls.canTopUp)
                    .help(topUpHelp)
            }
            if controls.checkRequired {
                Text("Plimsoll couldn't check this. Try again.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var topUpHelp: String {
        switch controls.topUpAvailability {
        case .available: return ""
        case .unavailable: return "Not available on this Mac."
        case .unknown: return "Plimsoll couldn't check this. Try again."
        }
    }
}

@MainActor
struct ChargingRuleRows: View {
    @ObservedObject var controls: AutomationControls
    let checkAgain: () -> Void

    var body: some View {
        Section {
            Toggle("Hold between \(controls.holdLower)% and \(controls.configuredLimit ?? 80)%", isOn: Binding(
                get: { controls.holdEnabled },
                set: { controls.setHold($0) }
            ))
            .disabled(!controls.canEditHold)
            if controls.canInhibit {
                Stepper(value: Binding(get: { controls.holdLower }, set: controls.setHoldLower),
                        in: 20...max(20, (controls.configuredLimit ?? 80) - 1)) {
                    Text("Hold range: \(controls.holdLower)%")
                }
                Text("Pauses charging at the upper value and resumes it at the lower value.")
                    .foregroundStyle(.secondary)
            } else if controls.holdAvailability == .unavailable {
                Text("Hold range needs pause and resume control, which this Mac doesn't provide. Use a single limit instead.")
                    .foregroundStyle(.secondary)
            } else if controls.holdAvailability == .unknown {
                Text("Plimsoll couldn't check for pause and resume control. Try again, or use a single limit.")
                    .foregroundStyle(.secondary)
                Button("Check Again", action: checkAgain)
            }
        }
        Section {
            Toggle("Pause charging when the battery is warm", isOn: Binding(
                get: { controls.heatEnabled },
                set: { controls.setHeat($0) }
            ))
            .disabled(!controls.canEditHeat)
            if controls.canHeat {
                Stepper(value: Binding(get: { controls.heatThreshold }, set: controls.setHeatThreshold), in: 30...50) {
                    Text("Threshold: \(controls.heatThreshold) °C")
                }
                Text("Pauses charging while the battery reports a high temperature and resumes it once the battery cools.")
                    .foregroundStyle(.secondary)
            } else if controls.heatAvailability == .unavailable {
                Text("Not available on this Mac.")
                    .foregroundStyle(.secondary)
            } else if controls.heatAvailability == .unknown {
                Text("Plimsoll couldn't check for temperature and pause control. Try again, or use a single limit.")
                    .foregroundStyle(.secondary)
                if controls.holdAvailability != .unknown { Button("Check Again", action: checkAgain) }
            }
        }
    }
}

@MainActor
struct DepartureRuleRows: View {
    @ObservedObject var controls: AutomationControls

    var body: some View {
        Section {
            Toggle("Charge to full before I leave", isOn: Binding(
                get: { controls.departureEnabled },
                set: { value in
                    if value { controls.confirmsDeparture = true }
                    else { controls.configureDeparture(enabled: false) }
                }
            ))
            .disabled(!controls.canTopUp && !controls.departureEnabled)
            if controls.canTopUp || controls.departureEnabled {
                DatePicker("Full by departure", selection: Binding(
                    get: { controls.departureTime },
                    set: { controls.setDepartureTime($0) }
                ), displayedComponents: .hourAndMinute)
                .environment(\.timeZone, controls.departureTimeZone)
                .disabled(!controls.canTopUp)
                let zone = controls.departureTimeZone
                let zoneName = zone.localizedName(for: .generic, locale: .current) ?? zone.identifier
                Text("When enabled, this schedule stays in \(zoneName) even if your Mac travels.")
                    .foregroundStyle(.secondary)
                HStack {
                    ForEach(1...7, id: \.self) { weekday in
                        Toggle(Calendar.current.veryShortStandaloneWeekdaySymbols[weekday - 1],
                               isOn: dayBinding(weekday))
                            .toggleStyle(.checkbox)
                    }
                }
                .disabled(!controls.canTopUp)
                Text("Plimsoll starts charging to 100% ahead of your time. This only works while Plimsoll is running, your Mac is awake and plugged in, and this Mac supports charging to full. It's a best effort, not a guarantee.")
                    .foregroundStyle(.secondary)
            } else if controls.topUpAvailability == .unavailable {
                Text("Full by departure needs charge-to-full support, which this Mac doesn't provide.")
                    .foregroundStyle(.secondary)
            } else if controls.topUpAvailability == .unknown {
                Text("Plimsoll couldn't check this. Try again.")
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $controls.confirmsDeparture) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Before you rely on this").font(.headline)
                Label("Plimsoll is running", systemImage: "checkmark")
                Label(controls.pluggedIn ? "Plugged in" : "Not plugged in",
                      systemImage: controls.pluggedIn ? "checkmark" : "xmark")
                Label("Charge to Full Once", systemImage: controls.canTopUp ? "checkmark" : "questionmark")
                HStack {
                    Spacer()
                    Button("Cancel") { controls.confirmsDeparture = false }
                    Button("Turn On") {
                        controls.configureDeparture(enabled: true)
                        controls.confirmsDeparture = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!controls.canTopUp || !controls.pluggedIn)
                }
            }
            .padding(20)
            .frame(width: 350)
        }
    }

    private func dayBinding(_ day: Int) -> Binding<Bool> {
        Binding(get: { controls.departureDays.contains(day) }, set: { value in
            var days = controls.departureDays
            if value { days.insert(day) } else { days.remove(day) }
            controls.setDepartureDays(days)
        })
    }
}
