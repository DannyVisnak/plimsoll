import Foundation
import PlimsollPresentation
import XCTest
@testable import PlimsollApp

final class AppPresetTests: XCTestCase {
    @MainActor
    func testClearingSavedPresetWorksOnBatteryAndNeverWritesToMacOS() async throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: id)
        }
        let store = LocalChargingStore(directory: folder)
        let now = Date()
        let ready = try status(power: "external", at: now)
        try await store.savePreset(.dock, limit: 80, status: ready, at: now)
        try await store.savePreset(.travel, limit: 90, status: ready, at: now)
        let client = ReadOnlyClient(sample: try status(power: "battery", at: now))
        let model = AppModel(client: client, defaults: defaults, localStore: store)
        await model.refresh()
        XCTAssertEqual(model.dockLimit, 80)

        await model.savePreset(.dock, limit: nil)

        XCTAssertNil(model.dockLimit)
        XCTAssertEqual(model.travelLimit, 90)
        let reopened = LocalChargingStore(directory: folder)
        let savedDock = try await reopened.presetLimit(.dock)
        let savedTravel = try await reopened.presetLimit(.travel)
        XCTAssertNil(savedDock)
        XCTAssertEqual(savedTravel, 90)
    }

    private func status(power: String, at date: Date) throws -> AppStatus {
        let payload = """
        {"percent":80,"powerSource":"\(power)","isCharging":false,"state":"holdingAtLimit","stateLine":"fixture",
         "native":{"state":"ready","settableLimits":[80,90],"currentLimit":80,"hasRecoveryRecord":false,"canRestore":false}}
        """
        return try AppStatus(data: Data(payload.utf8), sampledAt: date)
    }

    private struct ReadOnlyClient: PlimsollClient {
        let sample: AppStatus

        func status() async throws -> AppStatus { sample }
        func statusText() async throws -> String { "" }
        func doctorText() async throws -> String { "" }
        func setLimit(_ percent: Int) async throws -> AppCommandResult { try unexpectedMutation() }
        func restore(revision: UUID) async throws -> AppCommandResult { try unexpectedMutation() }
        func uninstall(revision: UUID) async throws -> AppCommandResult { try unexpectedMutation() }

        private func unexpectedMutation() throws -> AppCommandResult {
            XCTFail("Editing a preset must never write a Mac charge limit")
            throw CocoaError(.featureUnsupported)
        }
    }
}
