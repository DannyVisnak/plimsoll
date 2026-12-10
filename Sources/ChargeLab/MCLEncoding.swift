public enum MCLSelector: String, CaseIterable, Hashable {
    case isSupported = "isMCLSupported"
    case getLimit = "getMCLLimitWithError:"
    case isEnabled = "isMCLCurrentlyEnabled:"
    case setLimit = "setMCLLimit:error:"
    case enable = "enableMCL:"
    case disable = "disableMCL:"
    case temporarilyDisable = "temporarilyDisableMCL:"
    case currentLimit = "currentChargeLimit:"
    case plainInit = "init"
    case namedInit = "initWithClientName:"
    case alloc
}

public enum MCLEncoding {
    private static let integers = ["c", "C", "s", "S", "i", "I", "q", "Q"]
    private static let boolean = ["B", "c"]
    private static let booleanOrVoid = ["B", "c", "v"]
    private static let allowed: [MCLSelector: Set<String>] = [
        .isSupported: Set(boolean.map { $0 + "@:" }),
        .getLimit: Set((integers + ["@"]).map { $0 + "@:^@" }),
        .isEnabled: Set(boolean.map { $0 + "@:^@" }),
        .setLimit: Set(booleanOrVoid.flatMap { result in integers.map { result + "@:" + $0 + "^@" } }),
        .disable: Set(booleanOrVoid.map { $0 + "@:^@" }),
        .plainInit: ["@@:"],
        .namedInit: ["@@:@"],
        .alloc: ["@@:"]
    ]

    public static func allowsReadOnlyEnabledDiagnostic(_ encoding: String) -> Bool {
        stripOffsets(encoding) == "Q@:^@"
    }

    public static func allows(_ encoding: String, for selector: MCLSelector) -> Bool {
        allowed[selector]?.contains(stripOffsets(encoding)) == true
    }

    public static func stripOffsets(_ encoding: String) -> String {
        // Consume offsets only after complete types used by the allow-list. Keep any
        // unsupported syntax intact so array lengths, bit widths, qualifiers and
        // quoted names can never turn into an allowed signature.
        let bytes = Array(encoding.utf8)
        let single = Set("BcCsSiIqQv@:".utf8)
        var stripped: [UInt8] = []
        var index = 0

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 94, index + 1 < bytes.count, bytes[index + 1] == 64 { // ^@
                stripped.append(contentsOf: bytes[index...(index + 1)])
                index += 2
            } else if single.contains(byte) {
                stripped.append(byte)
                index += 1
            } else {
                return encoding
            }
            while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
        }
        return String(decoding: stripped, as: UTF8.self)
    }
}
