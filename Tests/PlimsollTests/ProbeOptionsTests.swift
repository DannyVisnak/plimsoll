import Foundation
import XCTest
@testable import plimsoll

final class ProbeOptionsTests: XCTestCase {
    func testStatusParsesTextJSONAndHelp() throws {
        XCTAssertEqual(try ProbeOptions(["status"]), .status(json: false))
        XCTAssertEqual(try ProbeOptions(["status", "--json"]), .status(json: true))
        for arguments in [["status", "--help"], ["status", "-h"], ["help", "status"]] {
            XCTAssertEqual(try ProbeOptions(arguments), .statusHelp)
        }
    }

    func testWatchParsesDefaultsAllOptionsAndHelp() throws {
        XCTAssertEqual(try ProbeOptions(["watch"]), .watch(interval: 60, logPath: nil, notify: false, once: false))
        XCTAssertEqual(
            try ProbeOptions(["watch", "--notify", "--log", "my log.txt", "--once", "--interval", "10"]),
            .watch(interval: 10, logPath: "my log.txt", notify: true, once: true)
        )
        for arguments in [["watch", "--help"], ["watch", "-h"], ["help", "watch"]] {
            XCTAssertEqual(try ProbeOptions(arguments), .watchHelp)
        }
    }

    func testNewCommandsRejectUnknownRepeatedAndInvalidOptions() {
        let cases: [[String]] = [
            ["status", "--json", "--json"], ["status", "--once"], ["status", "--help", "--json"],
            ["watch", "--json"], ["watch", "--interval"], ["watch", "--interval", "9"],
            ["watch", "--interval", "10.5"], ["watch", "--interval", "x"],
            ["watch", "--interval", "10", "--interval", "11"],
            ["watch", "--log"], ["watch", "--log", ""], ["watch", "--log", "--once"],
            ["watch", "--log", "-h"], ["watch", "--log", "first", "--log", "second"],
            ["watch", "--once", "--once"], ["watch", "--notify", "--notify"], ["watch", "--once", "--help"]
        ]
        for arguments in cases {
            XCTAssertThrowsError(try ProbeOptions(arguments), arguments.joined(separator: " "))
        }
    }

    func testHistoryRequiresExplicitJSONOrHelp() throws {
        XCTAssertEqual(try ProbeOptions(["history", "--json"]), .history)
        for arguments in [["history", "--help"], ["history", "-h"], ["help", "history"]] {
            XCTAssertEqual(try ProbeOptions(arguments), .historyHelp)
        }
        for arguments in [["history"], ["history", "--json", "--json"], ["history", "--out", "report.json"]] {
            XCTAssertThrowsError(try ProbeOptions(arguments))
        }
    }

    func testNativeCommandsParseAndRejectUnknownFlags() throws {
        XCTAssertEqual(try ProbeOptions(["set", "90", "--json"]), .set(percent: 90, json: true))
        XCTAssertEqual(try ProbeOptions(["set", "80"]), .set(percent: 80, json: false))
        XCTAssertEqual(try ProbeOptions(["restore", "--json"]), .restore(json: true, revision: nil))
        XCTAssertEqual(try ProbeOptions(["uninstall", "--json"]), .uninstall(json: true, revision: nil))
        XCTAssertEqual(try ProbeOptions(["full"]), .unavailable("full"))
        for arguments in [["set"], ["set", "80", "--json", "--json"], ["set", "x"],
                          ["restore", "--yes"], ["uninstall", "--bad"]] {
            XCTAssertThrowsError(try ProbeOptions(arguments))
        }
    }

    func testConditionalRestoreRequiresValidUniqueRevision() throws {
        let revision = UUID()
        let text = revision.uuidString
        XCTAssertEqual(try ProbeOptions(["restore", "--if-revision", text, "--json"]),
                       .restore(json: true, revision: revision))
        XCTAssertEqual(try ProbeOptions(["uninstall", "--json", "--if-revision", text]),
                       .uninstall(json: true, revision: revision))
        XCTAssertThrowsError(try ProbeOptions(["restore", "--if-revision"]))
        XCTAssertThrowsError(try ProbeOptions(["restore", "--if-revision", "invalid"]))
        XCTAssertThrowsError(try ProbeOptions(["uninstall", "--if-revision", text, "--if-revision", text]))
    }

    func testNotificationUsesAnEscapedAppleScriptStringArgument() {
        XCTAssertEqual(WatchCommand.notificationArguments(for: #"A "quote" and a \ slash"#), [
            "-e", #"display notification "A \"quote\" and a \\ slash" with title "Plimsoll""#
        ])
    }
}
