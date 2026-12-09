# Hardware provenance

| Hardware fact or interface | Source |
| --- | --- |
| IOKit looks up service classes, copies IORegistry properties, and manages connection and object lifetimes. | [Apple IOKit documentation](https://developer.apple.com/documentation/iokit) |
| `AppleSmartBattery` exposes current, maximum, and design capacity, cycle count, temperature, charging state, external power, fully charged state, adapter watts, and a charger reason. | This spec. The interpretation of the current/maximum ratio and the temperature unit is public interface knowledge and needs a device check. |
| `IOPlatformExpertDevice` publishes device identifiers including `IOPlatformSerialNumber` and `IOPlatformUUID`. | Public interface knowledge. The probe uses those values for redaction. |
| `AppleSMC` uses user-client type 0, struct method 2, and read commands 9 for key metadata and 5 for payload bytes. | Public interface knowledge. The transport call is documented in [Apple IOKit](https://developer.apple.com/documentation/iokit). |
| SMC request and response packets use an 80-byte layout with key info at byte 28, result at byte 40, command at byte 42, and up to 32 bytes of payload at byte 48. | Public interface knowledge. |
| Packet words are little-endian on supported Macs. Four-character codes are packed first character in the most significant byte. SMC payloads use big-endian unsigned integers, a one-byte flag, little-endian IEEE 754 floats, and opaque `hex_` bytes. | Public interface knowledge. |
| AppleSMC result `0x84` denotes a missing key. IOKit no-device, not-found, not-privileged, and not-permitted codes remain distinguishable from the device result. | Public interface knowledge and [Apple IOKit documentation](https://developer.apple.com/documentation/iokit). |
| The exact 15 SMC candidate keys and status categories. | This spec. |
| Model, chip brand, product version, build, and VM marker come from Darwin sysctl values. | This spec for `hw.model` and `kern.hv_vmm_present`. Other key names are public interface knowledge. [Apple sysctl manual](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/sysctl.3.html) |
| `system_profiler SPHardwareDataType -json` exposes a hardware section containing the system firmware value on supported hardware. | This spec. The JSON keys are public interface knowledge. |
| System hostname, computer name, and local hostname are available via Darwin and SystemConfiguration. | [Apple SystemConfiguration documentation](https://developer.apple.com/documentation/systemconfiguration) |
| The read-only `pmset` invocations are `-g batt` and `-g battlimit`. | This spec. |
| PowerUI framework path, Objective-C class name, and three presence selectors. | This spec. The check uses [Apple Foundation](https://developer.apple.com/documentation/foundation/nsobject) and dynamic loading. |
| Shortcuts executable path, process command, launch directory paths, and conflict name filters. | This spec. |
