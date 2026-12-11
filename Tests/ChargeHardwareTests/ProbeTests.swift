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
                frameworkLoaded: true, classExists: true, respondingSelectors: ["isMCLSupported"],
                instanceSelectorCandidates: ["isMCLSupported", "setMCLLimit:error:"],
                classSelectorCandidates: ["isSmartChargingEnabled"],
                candidateClasses: [
                    "PowerUISmartChargeClient": true, "PowerUIMCLClient": false,
                    "PowerUIChargeLimitClient": false, "PowerUISmartChargeManager": true
                ],
                classDetails: [
                    "PowerUISmartChargeClient": NativeClassDetails(
                        superclass: "NSObject", protocols: ["ExampleProtocol"],
                        initializers: ["initWithQueue:", "sharedClient"],
                        selectorEncodings: [
                            "initWithQueue:": "@24@0:8@16", "sharedClient": "@16@0:8",
                            "setMCLLimit:error:": "B28@0:8i16^@20"
                        ]
                    ),
                    "PowerUISmartChargeManager": NativeClassDetails(
                        initializers: ["sharedManager"], selectorEncodings: ["sharedManager": "@16@0:8"]
                    )
                ]
            ),
            shortcutsAvailable: true,
            namedConflicts: ["Sail"],
            verdicts: [
                "Native limit interface: class present, setter candidates: 1",
                "Legacy charge keys: candidates CH0B (2 bytes)"
            ]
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

        let textData = try ReportRendering.render(report, json: false, redactor: redactor)
        let human = String(decoding: textData, as: UTF8.self)
        XCTAssertTrue(human.contains("Native limit selectors (names only, never called)"))
        XCTAssertTrue(human.contains("Instance selectors: isMCLSupported, setMCLLimit:error:"))
        XCTAssertTrue(human.contains("Class selectors: isSmartChargingEnabled"))
        XCTAssertTrue(human.contains("PowerUISmartChargeClient: yes"))
        XCTAssertTrue(human.contains("PowerUIMCLClient: no"))
        XCTAssertTrue(human.contains("Native class metadata"))
        XCTAssertTrue(human.contains("Superclass: NSObject"))
        XCTAssertTrue(human.contains("Protocols: ExampleProtocol"))
        XCTAssertTrue(human.contains("Initializers: initWithQueue:, sharedClient"))
        XCTAssertTrue(human.contains("setMCLLimit:error: = B28@0:8i16^@20"))
        XCTAssertTrue(human.contains("sharedManager = @16@0:8"))
    }

    func testNativeLimitPresenceDecodesAndRoundTripsLegacyJSON() throws {
        let legacy = Data(#"{"frameworkLoaded":true,"classExists":true,"respondingSelectors":["isMCLSupported"]}"#.utf8)
        let decoder = JSONDecoder()
        let presence = try decoder.decode(NativeLimitPresence.self, from: legacy)
        XCTAssertTrue(presence.frameworkLoaded)
        XCTAssertTrue(presence.classExists)
        XCTAssertEqual(presence.respondingSelectors, ["isMCLSupported"])
        XCTAssertEqual(presence.instanceSelectorCandidates, [])
        XCTAssertEqual(presence.classSelectorCandidates, [])
        XCTAssertEqual(presence.candidateClasses, [:])
        XCTAssertNil(presence.classDetails)
        let encoded = try JSONEncoder().encode(presence)
        XCTAssertEqual(try decoder.decode(NativeLimitPresence.self, from: encoded), presence)
    }

    func testNativeClassDetailsDecodesSparseMetadataWithDefaults() throws {
        let data = Data(#"{"superclass":"NSObject"}"#.utf8)
        let details = try JSONDecoder().decode(NativeClassDetails.self, from: data)
        XCTAssertEqual(details, NativeClassDetails(superclass: "NSObject"))
    }

    func testFinalRedactionPreservesTheExactFixtureVerdict() throws {
        let expected = "Legacy charge keys: candidates CH0B (1 byte), CH0C (1 byte), ..."
        let verdicts = ["Native limit interface: absent", expected]
        // A host name can coincide with a fixed word in the verdict.
        let redactor = Redactor(homeDirectories: [], userNames: [], hostNames: ["keys"], deviceIdentifiers: [])
        try assertRenderedVerdicts(verdicts, expected: verdicts, redactor: redactor)
    }

    func testFinalRedactionPreservesIdentityFreeGeneratedVerdictLines() throws {
        let verdicts = CapabilityProbe.verdicts(
            nativeLimit: NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: []),
            candidates: [
                RouteCandidate(key: "CH0B", status: .present, size: 1, type: "flag"),
                RouteCandidate(key: "CH0C", status: .present, size: 1, type: "flag")
            ]
        )
        let redactor = Redactor(
            homeDirectories: ["/Users/fixture-user"], userNames: ["fixture-user"],
            hostNames: ["fixture-mac.local"], deviceIdentifiers: ["FIXTURE-IDENTIFIER"]
        )
        try assertRenderedVerdicts(verdicts, expected: verdicts, redactor: redactor)
    }

    func testFinalRedactionStillScrubsIdentityValuesInVerdicts() throws {
        let verdicts = ["Legacy charge keys: candidates CH0B (1 byte), FIXTURE-ID (1 byte)", "fixture-user"]
        let expected = ["Legacy charge keys: candidates CH0B (1 byte), *** (1 byte)", "***"]
        let redactor = Redactor(
            homeDirectories: [], userNames: ["fixture-user"], hostNames: [], deviceIdentifiers: ["FIXTURE-ID"]
        )
        try assertRenderedVerdicts(verdicts, expected: expected, redactor: redactor)
    }

    private func assertRenderedVerdicts(_ verdicts: [String], expected: [String], redactor: Redactor) throws {
        let report = ProbeReport(
            machine: MachineInfo(
                modelIdentifier: nil, chipBrand: nil, macOSVersion: nil,
                macOSBuild: nil, systemFirmwareVersion: nil, isVirtualMachine: nil
            ),
            battery: nil, rawBatteryProperties: [:],
            pmsetBattery: CommandOutput(stdout: "", stderr: "", exitCode: nil),
            pmsetBatteryLimit: CommandOutput(stdout: "", stderr: "", exitCode: nil),
            smcCandidates: [],
            nativeLimit: NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: []),
            shortcutsAvailable: false, namedConflicts: [], verdicts: verdicts
        )
        let textData = try ReportRendering.render(report, json: false, redactor: redactor)
        let lines = String(decoding: textData, as: UTF8.self).split(separator: "\n").map { String($0) }
        XCTAssertEqual(Array(lines.suffix(expected.count)), expected)
        let jsonData = try ReportRendering.render(report, json: true, redactor: redactor)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        XCTAssertEqual(object["verdicts"] as? [String], expected)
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
            nativeLimit: NativeLimitPresence(
                frameworkLoaded: true, classExists: true, respondingSelectors: [sensitive],
                instanceSelectorCandidates: ["instance \(sensitive)"],
                classSelectorCandidates: ["class \(sensitive)"],
                candidateClasses: ["candidate \(sensitive)": true],
                classDetails: [
                    "class \(sensitive)": NativeClassDetails(
                        superclass: sensitive, protocols: [sensitive], initializers: [sensitive],
                        selectorEncodings: ["selector \(sensitive)": sensitive]
                    )
                ]
            ),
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
                XCTAssertEqual(decoded.nativeLimit.instanceSelectorCandidates, ["instance *** | *** | ~ | *** | *** | ***"])
                XCTAssertEqual(decoded.nativeLimit.classSelectorCandidates, ["class *** | *** | ~ | *** | *** | ***"])
                XCTAssertEqual(decoded.nativeLimit.candidateClasses, ["candidate *** | *** | ~ | *** | *** | ***": true])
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
                frameworkLoaded: true, classExists: true, respondingSelectors: ["currentMCLLimit"],
                instanceSelectorCandidates: ["currentMCLLimit", "resetMCLLimit:"]
            ),
            candidates: candidates
        ), [
            "Native limit interface: class present, no setter candidate found",
            "Legacy charge keys: candidates CHTE (4 bytes)"
        ])
    }

    func testNativeVerdictCountsDistinctSetterNamesAcrossInstanceAndClassCandidates() {
        let presence = NativeLimitPresence(
            frameworkLoaded: true, classExists: true, respondingSelectors: [],
            instanceSelectorCandidates: ["resetTopOff:", "setMCLLimit:error:"],
            classSelectorCandidates: ["setMCLLimit:error:", "setSmartChargingEnabled:"]
        )
        XCTAssertEqual(CapabilityProbe.verdicts(nativeLimit: presence, candidates: []), [
            "Native limit interface: class present, setter candidates: 2", "Legacy charge keys: none readable"
        ])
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

    func testSelectorCandidatesFilterKeywordsAndClassifySetterNames() {
        let cases: [(name: String, candidate: Bool, setter: Bool)] = [
            ("isMCLSupported", true, false),
            ("setMCLLimit:error:", true, true),
            ("limit", true, false),
            ("currentChargeLimit", true, false),
            ("resetTopOff:", true, false),
            ("isSmartChargingEnabled", true, false),
            ("setManualCharge:", true, true),
            ("SetTopOff:", true, false),
            ("setUnrelated:", false, false),
            ("init", false, false)
        ]
        let names: [String] = cases.map { $0.name }
        let candidates = PrivatePresenceCheck.selectorCandidates(from: names + Array(names.reversed()))
        XCTAssertEqual(candidates, cases.filter { $0.candidate }.map { $0.name }.sorted())
        XCTAssertEqual(
            candidates.filter(PrivatePresenceCheck.isSetterCandidate),
            cases.filter { $0.setter }.map { $0.name }.sorted()
        )
    }

    func testClassDetailsSelectInitializerNamesAndRelevantEncodings() {
        let details = PrivatePresenceCheck.metadata(
            superclass: "NSObject", protocols: ["ZProtocol", "AProtocol"],
            instanceMethods: ["init": "@16@0:8", "currentChargeLimit:": "i24@0:8^@16", "otherClient": "v16@0:8"],
            classMethods: [
                "sharedInstance": "@16@0:8", "defaultInstance": "@16@0:8", "newInstance": "@16@0:8",
                "makeClient": "@16@0:8", "getManager:": "@24@0:8@16", "initUnexpected": "v16@0:8"
            ],
            inheritedCandidates: ["isMCLSupported": "B16@0:8"]
        )
        XCTAssertEqual(details.superclass, "NSObject")
        XCTAssertEqual(details.protocols, ["AProtocol", "ZProtocol"])
        XCTAssertEqual(details.initializers, ["defaultInstance", "getManager:", "init", "makeClient", "newInstance", "sharedInstance"])
        XCTAssertEqual(details.selectorEncodings["init"], "@16@0:8")
        XCTAssertEqual(details.selectorEncodings["currentChargeLimit:"], "i24@0:8^@16")
        XCTAssertEqual(details.selectorEncodings["isMCLSupported"], "B16@0:8")
        XCTAssertEqual(details.selectorEncodings["getManager:"], "@24@0:8@16")
        XCTAssertEqual(details.selectorEncodings.count, 8)
    }

    func testClassDetailsCapRetainsInitializersAndPrefersInstanceEncodingForDuplicateNames() {
        let instance: [String: String] = Dictionary(uniqueKeysWithValues:
            (100..<180).map { ("limit\($0)", "v16@0:8") } + [("init", "@16@0:8"), ("newLimit", "@16@0:8")]
        )
        let methods: [String: String] = Dictionary(uniqueKeysWithValues:
            (200..<280).map { ("limit\($0)", "B16@0:8") } + [("newLimit", "@24@0:8"), ("sharedManager", "@16@0:8")]
        )
        let details = PrivatePresenceCheck.metadata(
            superclass: nil, protocols: [], instanceMethods: instance, classMethods: methods, inheritedCandidates: [:]
        )
        XCTAssertEqual(details.selectorEncodings.count, 120)
        XCTAssertEqual(details.selectorEncodings["newLimit"], "@16@0:8")
        XCTAssertEqual(details.selectorEncodings["sharedManager"], "@16@0:8")
        XCTAssertEqual(details.selectorEncodings["limit100"], "v16@0:8")
        XCTAssertNil(details.selectorEncodings["limit279"])
    }

    func testSelectorCandidatesSortBeforeApplyingTheCap() {
        let selectors: [String] = (100..<190).reversed().map { "limit\($0)" }
        let expected: [String] = (100..<180).map { "limit\($0)" }
        XCTAssertEqual(PrivatePresenceCheck.selectorCandidates(from: selectors + selectors), expected)
    }

    func testConflictMatchingIsCaseInsensitiveAndReturnsOnlyNames() {
        XCTAssertEqual(CapabilityProbe.conflictNames(
            processList: "/Library/Application Support/AlDente/AlDente\n/usr/local/bin/batt\n/bin/ps\n",
            launchFileNames: ["Sail.plist", "com.example.BatFi.plist", "batt.plist", "battery-toolkit.plist",
                              "BCLM.plist", "unrelated.plist"]
        ), ["AlDente", "BCLM", "Sail", "batt", "battery-toolkit", "com.example.BatFi"])
    }

    func testConflictMatchingRequiresWholeComponentsAndExcludesAppleNames() {
        let cases: [(input: String, expected: [String])] = [
            ("BatteriesAvocadoWidgetExtension", []),
            ("batt", ["batt"]),
            ("cc.chlc.batt.plist", ["cc.chlc.batt"]),
            ("/Library/LaunchDaemons/cc.chlc.batt.plist", ["cc.chlc.batt"]),
            ("AlDente", ["AlDente"]),
            ("com.apphousekitchen.aldente-pro.helper.plist", ["com.apphousekitchen.aldente-pro.helper"]),
            ("org.apphousekitchen.helper.plist", ["org.apphousekitchen.helper"]),
            ("org.otherapphousekitchen.helper.plist", []),
            ("battery-toolkit", ["battery-toolkit"]),
            ("com.example.batterytoolkit-helper.PLIST", ["com.example.batterytoolkit-helper"]),
            ("com.apple.batteryintelligenced", []),
            ("COM.Apple.batt.plist", []),
            ("wholesail", []),
            ("sail", ["sail"]),
            ("start-sail_end", ["start-sail_end"]),
            ("start batfi end", ["start batfi end"]),
            ("start+sail+end", [])
        ]
        for (input, expected) in cases {
            XCTAssertEqual(CapabilityProbe.conflictNames(processList: input, launchFileNames: []), expected, input)
            XCTAssertEqual(CapabilityProbe.conflictNames(processList: "", launchFileNames: [input]), expected, input)
        }
        XCTAssertEqual(CapabilityProbe.conflictNames(processList: "", launchFileNames: ["sail\n.plist"]), [])
    }

    func testConflictMatchingRejectsSystemProcessesBeforeExtractingTheirNames() {
        let cases: [(path: String, expected: [String])] = [
            ("/System/Library/CoreServices/batteryd", []),
            ("/System/Library/CoreServices/batt", []),
            ("/Library/Application Support/AlDente/bin/helper", []),
            ("/Users/example/System/bin/batt", ["batt"]),
            ("  /opt/local/bin/batt  ", ["batt"])
        ]
        for (path, expected) in cases {
            XCTAssertEqual(CapabilityProbe.conflictNames(processList: path, launchFileNames: []), expected, path)
        }
    }

    func testProductionSourcesRestrictHardwareCallsToTheirApprovedFiles() throws {
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sourceDirectory, includingPropertiesForKeys: [.isRegularFileKey]
        ))
        let bridge = "ChargePowerUI/PowerUI.swift"
        let worker = "plimsoll/NativeLimitCommand.swift"
        let rules: [(pattern: String, allowedFiles: Set<String>)] = [
            (#"\b\w*(?:write_?key|key_?write|smc\w*write|write\w*smc|write\w*selector)\w*\b"#, []),
            (#"\bfunc\s+write\s*\(\s*(?:_\s+)?key\b"#, []),
            (#"\b(?:LabSMC|GuardedSMC|SMCBackend|SMCHold\w*|SMCCommands|SMCWatchdog)\b"#, []),
            (#"\bIORegistryEntrySetCFPropert\w*\b"#, []),
            (#"\bIOConnectCall\w*\b"#, ["ChargeHardware/SMCReader.swift"]),
            (#"\b(?:setMCLLimit|enableMCL|disableMCL|temporarilyDisableMCL|isMCLSupported|isMCLCurrentlyEnabled|getMCLLimitWithError|currentMCLLimit|currentChargeLimit)\s*\("#, []),
            (#"\b(?:PowerUI\w*|CheckedPowerUIMethod)\s*(?:\(|\.\s*\w+\s*\()"#, [bridge, worker]),
            (#"\bimport\s+ChargePowerUI\b|\.\s*(?:makeClient|transactionGetters|readOnlyDiagnosticGetters|printMetadata)\s*\("#, [worker]),
            (#"\b(?:NativeLimitControl|statusInWorker|mutateInWorker|performWrite)\s*\("#, [worker]),
            (#"\bperform\s*\(|\b(?:performSelector\w*|objc_msgSend\w*|NSInvocation|class_getMethodImplementation)\b"#, []),
            (#"\b(?:unsafeBitCast|method_getImplementation)\b"#, [bridge]),
            (#"(?<!\bself)\.\s*(?:init|alloc|allocWithZone|instancesRespond)\s*\("#, [])
        ]
        var scanned = Set<String>()
        for case let file as URL in files {
            let relative = String(file.path.dropFirst(sourceDirectory.path.count + 1))
            if ["ChargeLab", "plimsoll-lab"].contains(relative) {
                files.skipDescendants()
                continue
            }
            guard file.pathExtension == "swift",
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            scanned.insert(relative)
            for (pattern, allowedFiles) in rules where !allowedFiles.contains(relative) {
                XCTAssertNil(
                    source.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                    "Disallowed source pattern \(pattern) in \(relative)"
                )
            }
        }
        XCTAssertTrue(scanned.isSuperset(of: [
            bridge, worker, "ChargeHardware/SMCReader.swift", "ChargeHardware/PrivatePresenceCheck.swift",
            "plimsoll/main.swift", "PlimsollPresentation/PlimsollClient.swift", "PlimsollApp/PlimsollApp.swift"
        ]))
    }

    func testPlimsollSourcesDoNotInvokeTheLabExecutable() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let labReference = #"plimsoll[-_]lab|smc-(?:read|hold|restore)|mcl-(?:info|read|set|restore)"#
        for module in ["plimsoll", "PlimsollApp", "PlimsollPresentation"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: directory.appendingPathComponent(module), includingPropertiesForKeys: [.isRegularFileKey]
            ))
            var scanned = 0
            for case let file as URL in files {
                guard file.pathExtension == "swift",
                      try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                let source = try String(contentsOf: file, encoding: .utf8)
                XCTAssertNil(
                    source.range(of: labReference, options: [.regularExpression, .caseInsensitive]),
                    "Lab executable or command reference in \(module)/\(file.lastPathComponent)"
                )
                scanned += 1
            }
            XCTAssertGreaterThan(scanned, 0, module)
        }
    }

    func testProductionCLIDispatchesOnlyTheExpectedOperationsToTheNativeWorker() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/plimsoll", isDirectory: true)
        let main = try String(contentsOf: sources.appendingPathComponent("main.swift"), encoding: .utf8)
        let worker = try String(contentsOf: sources.appendingPathComponent("NativeLimitCommand.swift"), encoding: .utf8)
        let callPattern = try NSRegularExpression(pattern: #"\bNativeLimitCommand\s*\.\s*(\w+)\s*\("#)
        let calls = callPattern.matches(in: main, range: NSRange(main.startIndex..., in: main)).compactMap { match in
            Range(match.range(at: 1), in: main).map { String(main[$0]) }
        }
        XCTAssertEqual(calls, ["output", "runWorkerIfRequested", "status", "set", "restore"])
        let dispatchRules = [
            #"if try NativeLimitCommand\.runWorkerIfRequested\(arguments\) \{ exit\(0\) \}\s+switch try ProbeOptions\(arguments\)"#,
            #"case \.status\(let json\):\s+let native = json \? NativeLimitCommand\.status\(\) : nil"#,
            #"case \.set\(let target, let json\):\s+exit\(try emit\(NativeLimitCommand\.set\(target\), json: json\)\)"#,
            #"(?:case \.restore\(let json\), \.uninstall\(let json\):\s+exit\(try emit\(NativeLimitCommand\.restore\(\), json: json\)\)|case \.restore\(let json, let revision\), \.uninstall\(let json, let revision\):\s+exit\(try emit\(NativeLimitCommand\.restore\(revision: revision\), json: json\)\))"#,
            #"case \.doctor\(let json, let outputPath\):\s+let data = try CapabilityProbe\(\)\.render\(json: json\)"#
        ]
        for pattern in dispatchRules {
            XCTAssertNotNil(main.range(of: pattern, options: .regularExpression), pattern)
        }
        let workerRules = [
            #"runChild\(\.status,"#,
            #"runChild\(\.set\(target\),"#,
            #"runChild\(\.restore(?:\([^)]*\))?,"#,
            #"guard arguments\.first == workerFlag else \{ return false \}"#,
            #"case \["status"\]:\s+try output\(statusInWorker\(\)\)"#,
            #"guard let executable = runningExecutable\(\) else \{ return nil \}"#,
            #"process\.executableURL = executable\s+process\.arguments = request\.arguments"#,
            #"\b_NSGetExecutablePath\("#
        ]
        for pattern in workerRules {
            XCTAssertNotNil(worker.range(of: pattern, options: .regularExpression), pattern)
        }
    }
}
