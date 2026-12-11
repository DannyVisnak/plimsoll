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
| Lab only. AppleSMC struct command 6 writes a payload and requires root. On M1–M3, CH0B and CH0C use the single-byte values `02` for inhibit and `00` for release. | This spec, including supplied facts from [actuallymentor/battery](https://github.com/actuallymentor/battery) (MIT). The lab preserves the in-tree reader's layout. |
| Lab only. The supplied M1 Air on macOS 15.4.1 reported CH0B and CH0C as `hex_`, size 1 and `00`. The supplied M4 Air on macOS 27 did not expose those keys. | Owner observations in this spec. |
| Lab only. AppleSmartBattery `InstantAmperage` or `Amperage` is interpreted as signed milliamps. | Unverified lab assumption recorded in [LAB_CHANGES.md](../LAB_CHANGES.md). |
| Lab only. PowerUI MCL selectors on the M1 and the prospective return and argument encodings, initializer candidates, and 80–100 test range. | Runtime metadata names and safety constraints supplied in this spec. Actual signatures and initializer behavior require device verification. |
| PowerUI charge limit | Signatures come from read-only ObjC metadata inspection. Lab commit [a960ee0](https://github.com/DannyVisnak/plimsoll/commit/a960ee05edede18475ea760eb70444b4c75eafdd) verified 80→90→80 through the PowerUI setters, confirmed by a separate `pmset` readback. This ran on one physical M4 MacBook Air (Mac16,13) with macOS 27.0 (26A428), plugged into AC. The preview uses the same mechanism only on that model and build. It requires AC power and a verified 80/90 baseline, and it refuses if the readings disagree. |
