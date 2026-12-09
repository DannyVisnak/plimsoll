import ChargeCore
import Foundation

enum ReportRendering {
    static func render(_ report: ProbeReport, json: Bool, redactor: Redactor) throws -> Data {
        if json {
            return try jsonLine(report, redactor: redactor)
        }
        let rendered = try human(report, redactor: redactor)
        return Data(rendered.utf8)
    }

    static func jsonLine<T: Encodable>(_ value: T, redactor: Redactor) throws -> Data {
        var data = try redactedJSON(value, redactor: redactor, redactKeys: false)
        data.append(0x0a)
        return data
    }

    private static func human(_ report: ProbeReport, redactor: Redactor) throws -> String {
        let machine = report.machine
        var lines = [
            "Machine",
            "  Model: \(display(machine.modelIdentifier))",
            "  Chip: \(display(machine.chipBrand))",
            "  macOS: \(display(machine.macOSVersion))",
            "  macOS build: \(display(machine.macOSBuild))",
            "  System firmware: \(display(machine.systemFirmwareVersion))",
            "  Virtual machine: \(display(machine.isVirtualMachine.map(yesNo)))",
            "",
            "Battery"
        ]
        if let battery = report.battery {
            lines += [
                "  Charge: \(battery.percent)%",
                "  Charging: \(yesNo(battery.isCharging))",
                "  External power: \(yesNo(battery.externalPowerConnected))",
                "  Temperature (°C): \(display(battery.temperatureCelsius))",
                "  Cycle count: \(display(battery.cycleCount))",
                "  Design capacity: \(display(battery.designCapacity))",
                "  Maximum capacity: \(display(battery.maxCapacity))",
                "  Adapter watts: \(display(battery.adapterWatts))",
                "  Timestamp: \(ISO8601DateFormatter().string(from: battery.timestamp))"
            ]
        } else {
            lines.append("  Snapshot unavailable")
        }
        if report.rawBatteryProperties.isEmpty {
            lines.append("  Selected registry properties unavailable")
        } else {
            let data = try redactedJSON(report.rawBatteryProperties, redactor: redactor, redactKeys: true)
            let raw = String(decoding: data, as: UTF8.self)
            lines.append("  Selected registry properties")
            lines += raw.split(separator: "\n").map { "    " + String($0) }
        }
        lines += ["", "/usr/bin/pmset -g batt"] + commandLines(report.pmsetBattery)
        lines += ["", "/usr/bin/pmset -g battlimit"] + commandLines(report.pmsetBatteryLimit)

        lines += ["", "SMC candidates"]
        for candidate in report.smcCandidates {
            lines.append(candidateLine(candidate, redactor: redactor))
        }
        let native = report.nativeLimit
        lines += [
            "",
            "Native-limit presence",
            "  PowerUI framework loaded: \(yesNo(native.frameworkLoaded))",
            "  PowerUISmartChargeClient class present: \(yesNo(native.classExists))",
            "  Selectors recognized by instances: \(names(native.respondingSelectors))",
            "",
            "Native limit selectors (names only, never called)",
            "  Instance selectors: \(names(native.instanceSelectorCandidates))",
            "  Class selectors: \(names(native.classSelectorCandidates))"
        ]
        let classes: [String] = native.candidateClasses.sorted { $0.key < $1.key }.map { entry in
            "\(entry.key): \(yesNo(entry.value))"
        }
        lines.append("  Candidate classes: \(classes.isEmpty ? "unavailable" : classes.joined(separator: ", "))")
        if let details = native.classDetails, !details.isEmpty {
            lines += ["", "Native class metadata"]
            for className in details.keys.sorted() {
                guard let detail = details[className] else { continue }
                lines += [
                    "  \(className)",
                    "    Superclass: \(display(detail.superclass))",
                    "    Protocols: \(names(detail.protocols))",
                    "    Initializers: \(names(detail.initializers))"
                ]
                let encodings: [String] = detail.selectorEncodings.sorted { $0.key < $1.key }.map { entry in
                    "\(entry.key) = \(entry.value)"
                }
                lines.append("    Selector encodings: \(names(encodings))")
            }
        }
        lines += [
            "",
            "Shortcuts executable: \(report.shortcutsAvailable ? "present" : "absent")",
            "Named conflicts: \(names(report.namedConflicts))",
            ""
        ]
        return redactor.text(lines.joined(separator: "\n") + "\n") +
            report.verdicts.map { redactor.verdict($0) + "\n" }.joined()
    }

    private static func redactedJSON<T: Encodable>(_ value: T, redactor: Redactor, redactKeys: Bool) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let encoded = try encoder.encode(value)
        let decoded = try JSONDecoder().decode(PropertyValue.self, from: encoded)
        return try encoder.encode(redactor.redactJSONValue(decoded, redactKeys: redactKeys))
    }

    private static func commandLines(_ output: CommandOutput) -> [String] {
        var lines = ["  Exit code: \(display(output.exitCode))"]
        for (label, text) in [("stdout", output.stdout), ("stderr", output.stderr)] {
            let contents = text.trimmingCharacters(in: .newlines)
            lines.append(contents.isEmpty ? "  \(label): (empty)" : "  \(label):")
            if !contents.isEmpty {
                lines += contents.components(separatedBy: "\n").map { "    " + $0 }
            }
        }
        return lines
    }

    private static func candidateLine(_ candidate: RouteCandidate, redactor: Redactor) -> String {
        let rawError = candidate.infoError?.code ?? candidate.valueError?.code
        var status = candidate.status.rawValue
        if candidate.status == .error, let code = rawError {
            status += "(\(code))"
        }
        var parts = ["  \(candidate.key): \(status)"]
        if let size = candidate.size, let type = candidate.type {
            parts.append("info=\(size) bytes, type=\(redactor.text(type).debugDescription)")
        }
        if let value = candidate.valueHex { parts.append("value=\(value)") }
        if let error = candidate.infoError { parts.append("info: " + describe(error)) }
        if let error = candidate.valueError { parts.append("value: " + describe(error)) }
        return parts.joined(separator: " | ")
    }

    private static func describe(_ error: ProbeError) -> String {
        guard let code = error.code else { return error.message }
        return "\(error.message) (\(error.source.rawValue) code \(code))"
    }

    private static func display<T>(_ value: T?) -> String {
        value.map { String(describing: $0) } ?? "unavailable"
    }

    private static func names(_ values: [String]) -> String {
        values.isEmpty ? "none" : values.joined(separator: ", ")
    }

    private static func yesNo(_ value: Bool) -> String {
        value ? "yes" : "no"
    }
}
