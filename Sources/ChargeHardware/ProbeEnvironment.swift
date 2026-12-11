import ChargeCore
import CoreFoundation
import Darwin
import Dispatch
import Foundation
import SystemConfiguration

package enum ProbeEnvironment {
    static func hardwareProfile() -> [String: Any] {
        let output = ReadOnlyProcess.run("/usr/bin/system_profiler", ["SPHardwareDataType", "-json"])
        guard output.exitCode == 0,
              let object = try? JSONSerialization.jsonObject(with: Data(output.stdout.utf8)),
              let sections = object as? [String: Any],
              let hardware = sections["SPHardwareDataType"] as? [[String: Any]] else {
            return [:]
        }
        return hardware.first ?? [:]
    }

    package static func machine(profile: [String: Any]) -> MachineInfo {
        // VERIFY-ON-MAC: Confirm the sysctl names and profiler field names on macOS 14+ and in CI VMs.
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let fallbackVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return MachineInfo(
            modelIdentifier: sysctlString("hw.model") ?? (profile["machine_model"] as? String),
            chipBrand: sysctlString("machdep.cpu.brand_string") ?? (profile["chip_type"] as? String),
            macOSVersion: sysctlString("kern.osproductversion") ?? fallbackVersion,
            macOSBuild: sysctlString("kern.osversion"),
            systemFirmwareVersion: (profile["boot_rom_version"] as? String) ??
                (profile["system_firmware_version"] as? String),
            isVirtualMachine: sysctlInteger("kern.hv_vmm_present").map { $0 != 0 }
        )
    }

    static func redactor(profile: [String: Any], battery: [String: Any]) -> Redactor {
        let platform = BatteryReader.registryProperties(matching: "IOPlatformExpertDevice") ?? [:]
        let identifiers = Redactor.identifiers(in: profile) + Redactor.identifiers(in: platform) +
            Redactor.identifiers(in: battery)
        let environment = ProcessInfo.processInfo.environment
        let users = [NSUserName(), NSFullUserName()] + ["USER", "LOGNAME", "SUDO_USER"].compactMap { environment[$0] }
        var homes = [NSHomeDirectory()]
        if let home = environment["HOME"] { homes.append(home) }
        if let sudoUser = environment["SUDO_USER"], let home = NSHomeDirectoryForUser(sudoUser) {
            homes.append(home)
        }

        var hosts: [String] = []
        var nameBuffer = [CChar](repeating: 0, count: 256)
        let nameResult = nameBuffer.withUnsafeMutableBufferPointer { buffer in
            gethostname(buffer.baseAddress!, buffer.count)
        }
        if nameResult == 0 {
            let bytes = nameBuffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let hostname = String(decoding: bytes, as: UTF8.self)
            hosts.append(hostname)
            if let shortName = hostname.split(separator: ".").first {
                hosts.append(String(shortName))
            }
        }
        // VERIFY-ON-MAC: Confirm the imported SystemConfiguration name functions and NSString bridges.
        let computerName: CFString? = SCDynamicStoreCopyComputerName(nil, nil)
        if let computerName = computerName {
            let bridged: NSString = computerName as NSString
            hosts.append(bridged as String)
        }
        let localName: CFString? = SCDynamicStoreCopyLocalHostName(nil)
        if let localName = localName {
            let bridged: NSString = localName as NSString
            let host: String = bridged as String
            hosts.append(host)
            hosts.append(host + ".local")
        }

        return Redactor(homeDirectories: homes, userNames: users, hostNames: hosts, deviceIdentifiers: identifiers)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let result = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            sysctlbyname(name, buffer.baseAddress, &size, nil, 0)
        }
        guard result == 0, size > 0 else { return nil }
        let string = String(decoding: bytes.prefix(size).prefix(while: { $0 != 0 }), as: UTF8.self)
        return string.isEmpty ? nil : string
    }

    private static func sysctlInteger(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size else { return nil }
        return value
    }
}

package enum ReadOnlyProcess {
    private final class Capture {
        var data = Data()
    }

    package static func run(_ executable: String, _ arguments: [String]) -> CommandOutput {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            return CommandOutput(stdout: "", stderr: error.localizedDescription, exitCode: nil)
        }

        // Drain both streams while the child runs so a full pipe cannot block the other.
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        let stderrReadHandle = stderr.fileHandleForReading
        let captured = Capture()
        let stderrDrain = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: stderrDrain) {
            captured.data = stderrReadHandle.readDataToEndOfFile()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        stderrDrain.wait()

        return CommandOutput(
            stdout: String(decoding: output, as: UTF8.self),
            stderr: String(decoding: captured.data, as: UTF8.self),
            exitCode: process.terminationStatus
        )
    }
}
