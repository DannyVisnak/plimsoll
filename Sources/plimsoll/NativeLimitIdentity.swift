import CryptoKit
import Darwin
import Foundation
import IOKit
import SystemConfiguration

// Keep the device binding inside the local journal. No report includes it.
enum NativeLimitIdentity {
    static var machineBinding: String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { _ = IOObjectRelease(service) }
        let property = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)
        guard let raw = property?.takeRetainedValue() as? String, let uuid = UUID(uuidString: raw) else { return nil }
        let input = Data("io.github.dannyvnak.plimsoll.journal.v1:\(uuid.uuidString)".utf8)
        return Data(SHA256.hash(data: input)).base64EncodedString()
    }

    static var isActiveConsoleUser: Bool {
        var console = uid_t.max
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &console, nil),
              (name as String) != "loginwindow" else { return false }
        return matchesConsole(real: getuid(), effective: geteuid(), console: console)
    }

    static func matchesConsole(real: uid_t, effective: uid_t, console: uid_t?) -> Bool {
        effective != 0 && effective != uid_t.max && real == effective && console == effective
    }
}
