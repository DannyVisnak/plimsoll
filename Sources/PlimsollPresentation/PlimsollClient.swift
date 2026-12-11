import Foundation

public protocol PlimsollClient: Sendable {
    func status() async throws -> AppStatus
    func statusText() async throws -> String
    func doctorText() async throws -> String
    func setLimit(_ percent: Int) async throws -> AppCommandResult
    func restore(revision: UUID) async throws -> AppCommandResult
    func uninstall(revision: UUID) async throws -> AppCommandResult
}

public struct BundledPlimsoll: PlimsollClient {
    private enum Failure: Error {
        case missingExecutable, timedOut, missingOutput, invalidArgument
    }

    private let executable: URL?

    public init(bundle: Bundle = .main) {
        executable = bundle.url(forAuxiliaryExecutable: "plimsoll")
    }

    public func status() async throws -> AppStatus {
        let sampledAt = Date()
        let data = try await run(["status", "--json"])
        return try AppStatus(data: data, sampledAt: sampledAt)
    }

    public func statusText() async throws -> String {
        String(decoding: try await run(["status"]), as: UTF8.self)
    }

    public func doctorText() async throws -> String {
        String(decoding: try await run(["doctor"]), as: UTF8.self)
    }

    public func setLimit(_ percent: Int) async throws -> AppCommandResult {
        guard AppStatus.isAppleLimit(percent) else { throw Failure.invalidArgument }
        let data = try await run(["set", String(percent), "--json"], decodeErrorOutput: true)
        return try JSONDecoder().decode(AppCommandResult.self, from: data)
    }

    public func restore(revision: UUID) async throws -> AppCommandResult {
        let data = try await run(["restore", "--if-revision", revision.uuidString, "--json"], decodeErrorOutput: true)
        return try JSONDecoder().decode(AppCommandResult.self, from: data)
    }

    public func uninstall(revision: UUID) async throws -> AppCommandResult {
        let data = try await run(["uninstall", "--if-revision", revision.uuidString, "--json"], decodeErrorOutput: true)
        return try JSONDecoder().decode(AppCommandResult.self, from: data)
    }

    private func run(_ arguments: [String], decodeErrorOutput: Bool = false) async throws -> Data {
        guard let executable else { throw Failure.missingExecutable }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try Self.runProcess(executable, arguments: arguments, decodeErrorOutput: decodeErrorOutput)
                })
            }
        }
    }

    private static func runProcess(_ executable: URL, arguments: [String], decodeErrorOutput: Bool) throws -> Data {
        let files = FileManager.default
        let working = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: working, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: working) }
        let output = working.appendingPathComponent("output")
        guard files.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.missingOutput
        }
        let capture = try FileHandle(forWritingTo: output)
        defer { try? capture.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + .seconds(45)) == .success else {
            if process.isRunning { process.terminate() }
            throw Failure.timedOut
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 || decodeErrorOutput else {
            throw Failure.missingOutput
        }
        let attributes = try files.attributesOfItem(atPath: output.path)
        let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard (1...4_194_304).contains(bytes) else { throw Failure.missingOutput }
        return try Data(contentsOf: output)
    }
}
