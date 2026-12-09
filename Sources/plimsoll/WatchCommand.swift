import ChargeCore
import ChargeHardware
import Darwin
import Dispatch
import Foundation

enum WatchCommand {
    private enum LogError: Error {
        case couldNotOpen
    }

    static func run(interval: Int, logPath: String?, notify: Bool, once: Bool) throws {
        let interrupted = DispatchSemaphore(value: 0)
        let signalQueue = DispatchQueue(label: "plimsoll.watch.signals")
        let interruptSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        let terminateSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        _ = Darwin.signal(SIGINT, SIG_IGN)
        _ = Darwin.signal(SIGTERM, SIG_IGN)
        interruptSource.setEventHandler { _ = interrupted.signal() }
        terminateSource.setEventHandler { _ = interrupted.signal() }
        interruptSource.resume()
        terminateSource.resume()
        defer {
            interruptSource.cancel()
            terminateSource.cancel()
            _ = Darwin.signal(SIGINT, SIG_DFL)
            _ = Darwin.signal(SIGTERM, SIG_DFL)
        }

        let log = try logPath.map(openLog)
        defer { try? log?.close() }
        let formatter = ISO8601DateFormatter()
        var tracker = OvershootTracker()
        var initial = true

        while interrupted.wait(timeout: .now()) == .timedOut {
            let status = ChargeStatus.read()
            if interrupted.wait(timeout: .now()) == .success { return }

            let timestamp = formatter.string(from: status.sample.timestamp)
            let events = tracker.record(status.sample)
            if initial {
                try write(stateLine(for: status), timestamp: timestamp, log: log)
                initial = false
            }
            for event in events {
                if interrupted.wait(timeout: .now()) == .success { return }
                let message = line(for: event, status: status)
                try write(message, timestamp: timestamp, log: log)
                if notify {
                    switch event {
                    case .overshootStarted, .overshootEnded:
                        postNotification(message)
                    case .limitChanged, .stateChanged:
                        break
                    }
                }
            }

            if once { return }
            // Dispatch intervals are backed by signed nanoseconds.
            let deadline: DispatchTime = interval < Int(Int64.max / 1_000_000_000) ?
                .now() + .seconds(interval) : .distantFuture
            if interrupted.wait(timeout: deadline) == .success { return }
        }
    }

    private static func line(for event: OvershootTracker.Event, status: ChargeStatus) -> String {
        switch event {
        case .overshootStarted(let percent, let limit):
            return "Battery above the charge limit at \(percent)% (limit \(limit)%)."
        case .overshootEnded(let peak, let duration):
            let seconds = String(format: "%.0f", duration)
            return "Above-limit period ended. Peak \(peak)%, duration \(seconds) seconds."
        case .limitChanged(let old, let new):
            return "Limit changed outside Plimsoll: \(ChargeStatus.limitLabel(old)) to \(ChargeStatus.limitLabel(new))."
        case .stateChanged:
            return stateLine(for: status)
        }
    }

    private static func stateLine(for status: ChargeStatus) -> String {
        switch status.sample.state {
        case .aboveLimitNotCharging, .chargingPastLimit:
            return "\(status.stateLine) (\(status.powerLine))"
        default:
            return status.stateLine
        }
    }

    private static func write(_ message: String, timestamp: String, log: FileHandle?) throws {
        let data = Data("\(timestamp) \(message)\n".utf8)
        try FileHandle.standardOutput.write(contentsOf: data)
        try log?.write(contentsOf: data)
    }

    private static func openLog(_ path: String) throws -> FileHandle {
        let descriptor: Int32 = path.withCString { (fileName: UnsafePointer<CChar>) -> Int32 in
            Darwin.open(fileName, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, mode_t(0o666))
        }
        guard descriptor >= 0 else { throw LogError.couldNotOpen }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func notificationArguments(for message: String) -> [String] {
        let escaped = message.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return ["-e", "display notification \"\(escaped)\" with title \"Plimsoll\""]
    }

    private static func postNotification(_ message: String) {
        let output = ReadOnlyProcess.run("/usr/bin/osascript", notificationArguments(for: message))
        if output.exitCode != 0 {
            try? FileHandle.standardError.write(contentsOf: Data("Could not post a notification.\n".utf8))
        }
    }
}
