import ChargeCore
import Foundation

public struct CapabilityProbe {
    private static let smcKeys = [
        "CH0B", "CH0C", "CHTE", "CHIE", "CH0I", "CH0J", "CHWA", "BCLM",
        "ACLC", "BRSC", "B0CT", "TB0T", "bfD0", "bfE0", "bfF0"
    ]

    public init() {}

    public func run() -> ProbeReport {
        collect().report
    }

    package func render(json: Bool) throws -> Data {
        let (report, redactor) = collect()
        return try ReportRendering.render(report, json: json, redactor: redactor)
    }

    private func collect() -> (report: ProbeReport, redactor: Redactor) {
        let profile = ProbeEnvironment.hardwareProfile()
        let registryBattery = BatteryReader().registryProperties()
        let snapshot = BatteryReader.snapshot(from: registryBattery, timestamp: Date())
        let battery = registryBattery ?? [:]
        let redactor = ProbeEnvironment.redactor(profile: profile, battery: battery)
        let machine = redactor.machine(ProbeEnvironment.machine(profile: profile))
        let rawBattery = redactor.properties(BatteryReader.selectedProperties(from: battery))

        let pmsetBattery = redactor.output(ReadOnlyProcess.run("/usr/bin/pmset", ["-g", "batt"]))
        // VERIFY-ON-MAC: Observe how pmset reports battlimit on systems with and without that query.
        let pmsetLimit = redactor.output(ReadOnlyProcess.run("/usr/bin/pmset", ["-g", "battlimit"]))
        let candidates = Self.smcCandidates(opening: SMCReader.init, redactor: redactor)
        let nativeLimit = PrivatePresenceCheck.run()
        let shortcuts = FileManager.default.fileExists(atPath: "/usr/bin/shortcuts")
        let conflicts = Set(Self.findConflicts().map(redactor.text)).sorted()

        let report = ProbeReport(
            machine: machine,
            battery: snapshot,
            rawBatteryProperties: rawBattery,
            pmsetBattery: pmsetBattery,
            pmsetBatteryLimit: pmsetLimit,
            smcCandidates: candidates,
            nativeLimit: nativeLimit,
            shortcutsAvailable: shortcuts,
            namedConflicts: conflicts,
            verdicts: Self.verdicts(nativeLimit: nativeLimit, candidates: candidates)
        )
        return (report, redactor)
    }

    static func smcCandidates(opening: () throws -> SMCReader, redactor: Redactor) -> [RouteCandidate] {
        do {
            let reader = try opening()
            return smcKeys.map { key in
                candidate(
                    for: key, readInfo: reader.readKeyInfo, readBytes: reader.readKeyBytes, redactor: redactor
                )
            }
        } catch {
            let (status, issue) = describe(error)
            return smcKeys.map { RouteCandidate(key: $0, status: status, infoError: issue) }
        }
    }

    static func candidate(
        for key: String,
        readInfo: (String) throws -> SMCReader.KeyInfo,
        readBytes: (String, SMCReader.KeyInfo) throws -> [UInt8],
        redactor: Redactor
    ) -> RouteCandidate {
        let info: SMCReader.KeyInfo
        do {
            info = try readInfo(key)
        } catch {
            let (status, issue) = describe(error)
            return RouteCandidate(key: key, status: status, infoError: issue)
        }

        let type = redactor.text(info.type)
        guard info.size > 0 else {
            return RouteCandidate(key: key, status: .zeroSize, size: 0, type: type)
        }
        do {
            let bytes = try readBytes(key, info)
            guard let hex = redactor.hexBytes(bytes) else {
                let issue = ProbeError(source: .probe, message: "Value redacted")
                return RouteCandidate(key: key, status: .present, size: info.size, type: type, valueError: issue)
            }
            return RouteCandidate(key: key, status: .present, size: info.size, type: type, valueHex: hex)
        } catch {
            let (status, issue) = describe(error)
            return RouteCandidate(key: key, status: status, size: info.size, type: type, valueError: issue)
        }
    }

    static func verdicts(nativeLimit: NativeLimitPresence, candidates: [RouteCandidate]) -> [String] {
        let nativePresent = nativeLimit.frameworkLoaded && nativeLimit.classExists &&
            !nativeLimit.respondingSelectors.isEmpty
        let readable: [String] = candidates.compactMap { (candidate: RouteCandidate) -> String? in
            guard candidate.status == .present, let size = candidate.size else { return nil }
            let unit: String = size == 1 ? "byte" : "bytes"
            return "\(candidate.key) (\(size) \(unit))"
        }
        let legacy = readable.isEmpty ? "none readable" : "candidates " + readable.joined(separator: ", ")
        return [
            "Native limit interface: \(nativePresent ? "present" : "absent")",
            "Legacy charge keys: \(legacy)"
        ]
    }

    static func conflictNames(processList: String, launchFileNames: [String]) -> [String] {
        let needles = ["aldente", "batt", "sail", "batfi", "battery-toolkit", "bclm"]
        let commands: [Substring] = processList.split { (character: Character) -> Bool in
            character.isNewline
        }
        let runningNames: [String] = commands.map { (line: Substring) -> String in
            let command: String = String(line).trimmingCharacters(in: .whitespaces)
            let path: NSString = command as NSString
            return path.lastPathComponent
        }
        let launchNames: [String] = launchFileNames.map { (fileName: String) -> String in
            let path: NSString = fileName as NSString
            let label: NSString = path.lastPathComponent as NSString
            if label.pathExtension.lowercased() == "plist" { return label.deletingPathExtension }
            return label as String
        }
        let matches: [String] = (runningNames + launchNames).filter { (name: String) -> Bool in
            let lower: String = name.lowercased()
            return needles.contains { (needle: String) -> Bool in lower.contains(needle) }
        }
        return Set(matches).sorted()
    }

    private static func findConflicts() -> [String] {
        let manager = FileManager.default
        let processList = ReadOnlyProcess.run("/bin/ps", ["-axo", "comm"])
        let directories = ["/Library/LaunchDaemons", "/Library/LaunchAgents", NSHomeDirectory() + "/Library/LaunchAgents"]
        let launchFileNames = directories.flatMap { (try? manager.contentsOfDirectory(atPath: $0)) ?? [] }
        return conflictNames(processList: processList.stdout, launchFileNames: launchFileNames)
    }

    private static func describe(_ error: Error) -> (RouteCandidate.Status, ProbeError) {
        if let failure = error as? SMCReader.Failure {
            return (failure.routeStatus, failure.probeError)
        }
        return (.error, ProbeError(source: .probe, message: "Unexpected SMC reader failure"))
    }
}
