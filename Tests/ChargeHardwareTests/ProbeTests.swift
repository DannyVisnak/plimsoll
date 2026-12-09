import ChargeCore
import Foundation
import XCTest
@testable import ChargeHardware

final class ProbeTests: XCTestCase {
    func testProbeReportJSONRoundTripPreservesAllSectionsAndStatuses() throws {
        let routes: [RouteCandidate] = [
            RouteCandidate(key: "CH0B", status: .present, size: 2, type: "ui16", valueHex: "1234"),
            RouteCandidate(key: "CH0C", status: .zeroSize, size: 0, type: "hex_"),
            RouteCandidate(
                key: "CHTE", status: .notFound,
                infoError: ProbeError(source: .smc, code: 0x84, message: "SMC reported a missing key")
            ),
            RouteCandidate(
                key: "CHIE", status: .notPrivileged, size: 1, type: "flag",
                valueError: ProbeError(source: .ioKit, code: -536_870_207, message: "IOKit denied access")
            ),
            RouteCandidate(
                key: "CH0I", status: .error, size: 1, type: "flag",
                valueError: ProbeError(source: .smc, code: 3, message: "SMC reported an error")
            )
        ]
        let report = ProbeReport(
            machine: MachineInfo(
                modelIdentifier: "MacBookExample1,1", chipBrand: "Apple Example", macOSVersion: "26.0",
                macOSBuild: "25A123", systemFirmwareVersion: "iBoot-example", isVirtualMachine: false
            ),
            battery: BatterySnapshot(
                percent: 71, isCharging: false, externalPowerConnected: true,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000)
            ),
            rawBatteryProperties: [
                "CurrentCapacity": .integer(71), "ExternalConnected": .bool(true),
                "AdapterDetails": .object(["Watts": .integer(67)]),
                "ChargerData": .object(["NotChargingReason": .array([.string("fixture"), .null])]),
                "Temperature": .number(2_900.5), "MaxCapacity": .unsignedInteger(UInt64.max)
            ],
            pmsetBattery: CommandOutput(stdout: "AC Power", stderr: "", exitCode: 0),
            pmsetBatteryLimit: CommandOutput(stdout: "", stderr: "unsupported", exitCode: 1),
            smcCandidates: routes,
            nativeLimit: NativeLimitPresence(
                frameworkLoaded: true, classExists: true, respondingSelectors: ["isMCLSupported"]
            ),
            shortcutsAvailable: true,
            namedConflicts: ["Sail"],
            verdicts: ["Native limit interface: present", "Legacy charge keys: candidates CH0B (2 bytes)"]
        )

        let redactor = Redactor(homeDirectories: [], userNames: [], hostNames: [], deviceIdentifiers: [])
        let data = try ReportRendering.render(report, json: true, redactor: redactor)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(ProbeReport.self, from: data), report)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let battery = try XCTUnwrap(object["battery"] as? [String: Any])
        XCTAssertEqual(battery["timestamp"] as? String, "2027-01-15T08:00:00Z")
        let raw = try XCTUnwrap(object["rawBatteryProperties"] as? [String: Any])
        XCTAssertEqual(raw["CurrentCapacity"] as? Int, 71)
        XCTAssertEqual(raw["ExternalConnected"] as? Bool, true)
    }

    func testRedactionReplacesHomeAndRemovesDeviceAndUserIdentifiers() {
        let uuid = "0BADBEEF-0DAD-4A00-ABCD-123456789012"
        let redactor = Redactor(
            homeDirectories: ["/Users/example", "/Users/example/alternate"],
            userNames: ["example", "Example Person"],
            hostNames: ["lab-mac", "lab-mac.local"],
            deviceIdentifiers: ["EXAMP1ESER1AL"]
        )
        let text = redactor.text(
            "/Users/example/alternate/report /Users/example/bin example exampled " +
            "LAB-MAC.local Lab-Mac Example Person examp1eser1al \(uuid)"
        )
        XCTAssertEqual(text, "~/report ~/bin *** exampled *** *** *** *** ***")
        XCTAssertEqual(redactor.text("EV_SERIAL=EXAMP1ESER1AL"), "EV_SERIAL=***")
        XCTAssertEqual(redactor.text("Hardware UUID: \(uuid.lowercased())"), "Hardware UUID: ***")
        XCTAssertEqual(redactor.text("/Users/exampled/file"), "/Users/exampled/file")
        XCTAssertNil(redactor.hexBytes(Array("EXAMP1ESER1AL".utf8)))
        XCTAssertEqual(redactor.hexBytes([0, 0x0f, 0xab]), "000fab")
    }

    func testRedactionPreservesShortUserNamesButStillRedactsHomeAndHost() {
        let redactor = Redactor(
            homeDirectories: ["/Users/al"], userNames: ["x", "al", "  y  "], hostNames: ["vm"],
            deviceIdentifiers: []
        )
        XCTAssertEqual(redactor.text("x al y vm /Users/al/report"), "x al y *** ~/report")
    }

    func testRedactionDropsSerialUUIDAndUDIDPropertiesRecursively() {
        let redactor = Redactor(
            homeDirectories: ["/Users/example"], userNames: ["example"], hostNames: [], deviceIdentifiers: []
        )
        let adapter: [String: Any] = ["watts": 67, "SerialString": "secret", "path": "/Users/example/setup"]
        let firstEntry: [String: Any] = ["nestedUUIDValue": "more", "name": "example"]
        let secondEntry: [String: Any] = ["Serial": "fixture", "Hardware UDID": "hardware"]
        let entries: [[String: Any]] = [firstEntry, secondEntry]
        let source: [String: Any] = [
            "SerialNumber": "device", "hardware_uuid": "id", "provisioning_UDID": "provision",
            "CycleCount": 17, "AdapterDetails": adapter, "Entries": entries
        ]

        XCTAssertEqual(redactor.properties(source), [
            "CycleCount": .integer(17),
            "AdapterDetails": .object(["watts": .integer(67), "path": .string("~/setup")]),
            "Entries": .array([.object(["name": .string("***")]), .object([:])])
        ])
        XCTAssertEqual(Set(Redactor.identifiers(in: source)), [
            "device", "id", "provision", "secret", "more", "fixture", "hardware"
        ])
    }

    func testFinalJSONAndTextRedactEveryFreeTextReportField() throws {
        let user = "fixture-user"
        let host = "fixture-host.local"
        let home = "/Users/Fixture Folder"
        let serial = "FIXTURE-SERIAL"
        let escapedIdentifier = #"FIXTURE"QUOTED\SERIAL"#
        let uuid = "0BADBEEF-0DAD-4A00-ABCD-123456789012"
        let secrets: [String] = [user, host, home, serial, escapedIdentifier, uuid]
        let sensitive = secrets.joined(separator: " | ")
        let redactor = Redactor(
            homeDirectories: [home], userNames: [user, "machine", "true"], hostNames: [host],
            deviceIdentifiers: [serial, escapedIdentifier, uuid]
        )
        let issue = ProbeError(source: .smc, code: 3, message: sensitive)
        let route = RouteCandidate(
            key: sensitive, status: .error, size: 1, type: sensitive, valueHex: sensitive,
            infoError: issue, valueError: issue
        )
        let properties: [String: PropertyValue] = [
            "field \(user) \(home)": .array([.string(sensitive), .object(["Hardware UDID": .string("UNLISTED-UDID")])]),
            "note": .string("machine true")
        ]
        let output = CommandOutput(stdout: sensitive, stderr: sensitive, exitCode: 1)
        let report = ProbeReport(
            machine: MachineInfo(
                modelIdentifier: sensitive, chipBrand: sensitive, macOSVersion: sensitive,
                macOSBuild: sensitive, systemFirmwareVersion: sensitive, isVirtualMachine: true
            ),
            battery: nil,
            rawBatteryProperties: properties,
            pmsetBattery: output,
            pmsetBatteryLimit: output,
            smcCandidates: [route],
            nativeLimit: NativeLimitPresence(frameworkLoaded: true, classExists: true, respondingSelectors: [sensitive]),
            shortcutsAvailable: true,
            namedConflicts: [sensitive],
            verdicts: [sensitive]
        )

        for json in [true, false] {
            let data = try ReportRendering.render(report, json: json, redactor: redactor)
            let rendered = String(decoding: data, as: UTF8.self)
            for secret in secrets + ["UNLISTED-UDID", "Hardware UDID", #"FIXTURE\"QUOTED\\SERIAL"#] {
                XCTAssertFalse(rendered.localizedCaseInsensitiveContains(secret), "Leaked \(secret) in doctor output")
            }
            XCTAssertTrue(rendered.contains("~"))
            XCTAssertTrue(rendered.contains("***"))
            if json {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let decoded = try decoder.decode(ProbeReport.self, from: data)
                XCTAssertEqual(decoded.machine.isVirtualMachine, true)
                XCTAssertEqual(decoded.rawBatteryProperties["note"], .string("*** ***"))
                XCTAssertEqual(decoded.rawBatteryProperties["field *** ~"], .array([
                    .string("*** | *** | ~ | *** | *** | ***"), .object([:])
                ]))
            }
        }
    }

    func testReportPreservesFailedCommandsAndRedactsTheirOutput() {
        let raw = CommandOutput(stdout: "/Users/example", stderr: "error on lab-mac", exitCode: 1)
        let redactor = Redactor(
            homeDirectories: ["/Users/example"], userNames: ["example"], hostNames: ["lab-mac"], deviceIdentifiers: []
        )
        XCTAssertEqual(redactor.output(raw), CommandOutput(stdout: "~", stderr: "error on ***", exitCode: 1))
    }

    func testReadOnlyProcessCapturesBothStreamsAndTheExitCode() {
        let output = ReadOnlyProcess.run("/bin/sh", ["-c", "printf out; printf err >&2; exit 7"])
        XCTAssertEqual(output, CommandOutput(stdout: "out", stderr: "err", exitCode: 7))
        let missing = ReadOnlyProcess.run("/dev/null/command", [])
        XCTAssertNil(missing.exitCode)
        XCTAssertFalse(missing.stderr.isEmpty)
    }

    func testReadOnlyProcessUsesNullDeviceForStandardInput() {
        let output = ReadOnlyProcess.run("/bin/sh", ["-c", "if IFS= read -r line; then exit 7; fi; printf eof"])
        XCTAssertEqual(output, CommandOutput(stdout: "eof", stderr: "", exitCode: 0))
    }

    func testSMCReadFailuresMapToStatusesWithOriginalCodes() {
        let missing = SMCReader.Failure.keyResult(operation: .readKeyInfo, code: 0x84)
        XCTAssertEqual(missing.routeStatus, .notFound)
        XCTAssertEqual(missing.probeError.code, 0x84)
        XCTAssertEqual(missing.probeError.source, .smc)

        let privilegeCode = Int32(bitPattern: 0xe000_02c1)
        let denied = SMCReader.Failure.ioKit(operation: .open, code: privilegeCode)
        XCTAssertEqual(denied.routeStatus, .notPrivileged)
        XCTAssertEqual(denied.probeError.code, Int64(privilegeCode))
        XCTAssertEqual(denied.probeError.source, .ioKit)

        let otherCode = Int32(bitPattern: 0xe000_02bc)
        let other = SMCReader.Failure.ioKit(operation: .readKeyBytes, code: otherCode)
        XCTAssertEqual(other.routeStatus, .error)
        XCTAssertEqual(other.probeError.code, Int64(otherCode))
        XCTAssertEqual(SMCReader.Failure.serviceUnavailable.routeStatus, .notFound)
        XCTAssertNil(SMCReader.Failure.serviceUnavailable.probeError.code)
    }

    func testProbeHandlesAnAbsentSMCAndPreservesCandidateKeyOrder() {
        let redactor = Redactor(homeDirectories: [], userNames: [], hostNames: [], deviceIdentifiers: [])
        let candidates = CapabilityProbe.smcCandidates(
            opening: { throw SMCReader.Failure.serviceUnavailable },
            redactor: redactor
        )
        XCTAssertEqual(candidates.map(\.key), [
            "CH0B", "CH0C", "CHTE", "CHIE", "CH0I", "CH0J", "CHWA", "BCLM",
            "ACLC", "BRSC", "B0CT", "TB0T", "bfD0", "bfE0", "bfF0"
        ])
        XCTAssertTrue(candidates.allSatisfy {
            $0.status == .notFound && $0.size == nil && $0.valueHex == nil && $0.infoError != nil
        })
        XCTAssertEqual(CapabilityProbe.verdicts(
            nativeLimit: NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: []),
            candidates: candidates
        ), ["Native limit interface: absent", "Legacy charge keys: none readable"])
    }

    func testVerdictsDescribeReadableKeysAsCandidates() {
        let candidates = [
            RouteCandidate(key: "CHTE", status: .present, size: 4, type: "ui32", valueHex: "00000001"),
            RouteCandidate(key: "CH0C", status: .zeroSize, size: 0, type: "hex_")
        ]
        XCTAssertEqual(CapabilityProbe.verdicts(
            nativeLimit: NativeLimitPresence(
                frameworkLoaded: true, classExists: true, respondingSelectors: ["currentMCLLimit"]
            ),
            candidates: candidates
        ), ["Native limit interface: present", "Legacy charge keys: candidates CHTE (4 bytes)"])
    }

    func testSMCCandidatePreservesMetadataForZeroSizeAndReadFailure() {
        let redactor = Redactor(homeDirectories: [], userNames: [], hostNames: [], deviceIdentifiers: [])
        let empty = CapabilityProbe.candidate(
            for: "CH0C",
            readInfo: { _ in SMCReader.KeyInfo(size: 0, type: "hex_") },
            readBytes: { _, _ in
                XCTFail("A zero-size key requires no byte read")
                return []
            },
            redactor: redactor
        )
        XCTAssertEqual(empty, RouteCandidate(key: "CH0C", status: .zeroSize, size: 0, type: "hex_"))

        let info = SMCReader.KeyInfo(size: 1, type: "flag")
        let present = CapabilityProbe.candidate(
            for: "CH0B", readInfo: { _ in info }, readBytes: { _, _ in [0x01] }, redactor: redactor
        )
        XCTAssertEqual(present, RouteCandidate(key: "CH0B", status: .present, size: 1, type: "flag", valueHex: "01"))

        let failure = SMCReader.Failure.ioKit(operation: .readKeyBytes, code: Int32(bitPattern: 0xe000_02e2))
        let denied = CapabilityProbe.candidate(
            for: "CH0B", readInfo: { _ in info }, readBytes: { _, _ in throw failure }, redactor: redactor
        )
        XCTAssertEqual(denied, RouteCandidate(
            key: "CH0B", status: .notPrivileged, size: 1, type: "flag", valueError: failure.probeError
        ))
    }

    func testAnUnavailablePrivateFrameworkIsNormallyAbsent() {
        let path = "/dev/null/PowerUI"
        XCTAssertEqual(
            PrivatePresenceCheck.run(frameworkExecutable: path),
            NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: [])
        )
    }

    func testConflictMatchingIsCaseInsensitiveAndReturnsOnlyNames() {
        XCTAssertEqual(CapabilityProbe.conflictNames(
            processList: "/Library/Application Support/AlDente/AlDente\n/usr/local/bin/batt\n/bin/ps\n",
            launchFileNames: ["Sail.plist", "com.example.BatFi.plist", "batt.plist", "battery-toolkit.plist",
                              "BCLM.plist", "unrelated.plist"]
        ), ["AlDente", "BCLM", "Sail", "batt", "battery-toolkit", "com.example.BatFi"])
    }

    func testSourcesContainNoSMCWriteSelectorsOrCallsToPowerUISetters() throws {
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sourceDirectory, includingPropertiesForKeys: [.isRegularFileKey]
        ))
        let patterns = [
            #"\b\w*(?:write_?key|key_?write|smc\w*write|write\w*smc|write\w*selector)\w*\b"#,
            #"\bfunc\s+write\s*\(\s*(?:_\s+)?key\b"#,
            #"\bsetMCLLimit\s*\("#,
            #"\bperform(?:Selector)?\s*\("#
        ]
        var scanned = 0

        for case let file as URL in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            scanned += 1
            for pattern in patterns {
                XCTAssertNil(
                    source.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                    "Disallowed source pattern \(pattern) in \(file.lastPathComponent)"
                )
            }
        }

        XCTAssertGreaterThan(scanned, 0)
    }
}
