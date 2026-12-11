import ChargeLab
import ChargeHardware
import CoreFoundation
import Darwin
import Foundation
import ObjectiveC

// An IMP returning an object is unmanaged at the cast boundary. The initializer
// consumes the allocation and returns +1. A getter returns +0.
private typealias ObjCResult = Unmanaged<AnyObject>?
private typealias ErrorOut = AutoreleasingUnsafeMutablePointer<NSError?>

package struct CheckedPowerUIMethod {
    let kind: MCLSelector
    let selector: Selector
    let implementation: IMP
    package let signature: String

    fileprivate init(kind: MCLSelector, selector: Selector, implementation: IMP, signature: String) {
        self.kind = kind
        self.selector = selector
        self.implementation = implementation
        self.signature = signature
    }
}

package struct PowerUIGetters {
    package let supported: CheckedPowerUIMethod
    package let enabled: CheckedPowerUIMethod
    package let limit: CheckedPowerUIMethod
}

package struct PowerUI {
    private struct ListedMethod {
        let method: Method
        let encoding: String?
        let isClassMethod: Bool
    }

    private static let className = "PowerUISmartChargeClient"
    private static let frameworkPath = "/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI"
    private static let inspected: [MCLSelector] = [
        .isSupported, .getLimit, .isEnabled, .setLimit, .enable, .disable, .temporarilyDisable, .currentLimit
    ]

    private let frameworkLoaded: Bool
    private let cls: AnyClass?
    private let instanceMethods: [String: [ListedMethod]]

    package init() {
        // Keep the framework loaded for the life of this short-lived process.
        frameworkLoaded = dlopen(Self.frameworkPath, RTLD_LAZY | RTLD_LOCAL) != nil
        let clientClass: AnyClass? = frameworkLoaded ? objc_lookUpClass(Self.className) : nil
        cls = clientClass
        instanceMethods = Self.methods(on: clientClass)
    }

    package func printMetadata() {
        print("PowerUI framework loaded: \(frameworkLoaded).")
        print("\(Self.className) present: \(cls != nil).")
        for selector in Self.inspected {
            print(Self.line(selector.rawValue, methods: instanceMethods))
        }
        for line in initializerLines() { print(line) }
    }

    func getters() throws -> PowerUIGetters {
        try PowerUIGetters(
            supported: require(.isSupported), enabled: require(.isEnabled), limit: require(.getLimit)
        )
    }

    package func readOnlyDiagnosticGetters() throws -> PowerUIGetters {
        let enabled: CheckedPowerUIMethod
        do {
            enabled = try require(.isEnabled)
        } catch {
            guard let entries = instanceMethods[MCLSelector.isEnabled.rawValue], entries.count == 1,
                  let entry = entries.first, !entry.isClassMethod, let encoding = entry.encoding,
                  MCLEncoding.allowsReadOnlyEnabledDiagnostic(encoding) else { throw error }
            enabled = CheckedPowerUIMethod(
                kind: .isEnabled, selector: method_getName(entry.method),
                implementation: method_getImplementation(entry.method),
                signature: MCLEncoding.stripOffsets(encoding)
            )
        }
        return PowerUIGetters(supported: try require(.isSupported), enabled: enabled, limit: try require(.getLimit))
    }

    package func transactionGetters() throws -> PowerUIGetters {
        do {
            return try getters()
        } catch {
            let signatureError = error
            let diagnosticGetters: PowerUIGetters
            do {
                diagnosticGetters = try readOnlyDiagnosticGetters()
            } catch {
                throw signatureError
            }
            guard diagnosticGetters.enabled.signature == "Q@:^@",
                  ObservedUnsignedMCLHost.matchesCurrentHost() else {
                throw signatureError
            }
            return diagnosticGetters
        }
    }

    package func require(_ selector: MCLSelector) throws -> CheckedPowerUIMethod {
        try Self.checked(selector, methods: instanceMethods)
    }

    package func makeClient(
        name: String = "plimsoll-lab", diagnostic: (String) -> Void = labError
    ) throws -> PowerUIClient {
        guard let cls = cls, Self.isNSObjectSubclass(cls) else {
            for line in initializerLines() { diagnostic(line) }
            throw LabFailure("\(Self.className) is unavailable or has no NSObject ancestry.", status: 6)
        }

        let initializer: CheckedPowerUIMethod
        let allocation: CheckedPowerUIMethod
        do {
            // Prefer a named initializer if one is exposed. With an incompatible
            // named initializer, don't guess whether inherited init is meaningful.
            let name: MCLSelector = instanceMethods[MCLSelector.namedInit.rawValue] == nil ? .plainInit : .namedInit
            initializer = try require(name)
            allocation = try Self.checked(.alloc, methods: Self.methods(on: object_getClass(cls)))
        } catch {
            for line in initializerLines() { diagnostic(line) }
            throw error
        }

        typealias Alloc = @convention(c) (AnyClass, Selector) -> ObjCResult
        let allocate = unsafeBitCast(allocation.implementation, to: Alloc.self)
        guard let allocated = allocate(cls, allocation.selector) else {
            throw LabFailure("PowerUI client allocation returned nil.", status: 6)
        }

        let result: ObjCResult
        if initializer.kind == .namedInit {
            typealias NamedInit = @convention(c) (AnyObject, Selector, NSString) -> ObjCResult
            let initialize = unsafeBitCast(initializer.implementation, to: NamedInit.self)
            result = initialize(allocated.takeUnretainedValue(), initializer.selector, name as NSString)
        } else {
            typealias PlainInit = @convention(c) (AnyObject, Selector) -> ObjCResult
            let initialize = unsafeBitCast(initializer.implementation, to: PlainInit.self)
            result = initialize(allocated.takeUnretainedValue(), initializer.selector)
        }
        guard let initialized = result else {
            throw LabFailure("PowerUI client initializer returned nil.", status: 6)
        }
        let object = initialized.takeRetainedValue()
        guard let actualType = object_getClass(object), ObjectIdentifier(actualType) == ObjectIdentifier(cls) else {
            throw LabFailure("PowerUI initializer returned an unexpected object class.", status: 6)
        }
        return PowerUIClient(object: object)
    }

    private func initializerLines() -> [String] {
        let initializers = instanceMethods.keys.filter { $0.hasPrefix("init") }.sorted()
        if initializers.isEmpty { return ["Initializers: none found."] }
        return ["Initializers:"] + initializers.map { "  " + Self.line($0, methods: instanceMethods) }
    }

    private static func line(_ name: String, methods: [String: [ListedMethod]]) -> String {
        guard let entries = methods[name] else { return "\(name) absent" }
        let encodings = entries.map { $0.encoding ?? "unavailable" }.joined(separator: ", ")
        return "\(name) present encoding=\(encodings)"
    }

    private static func checked(
        _ kind: MCLSelector, methods: [String: [ListedMethod]]
    ) throws -> CheckedPowerUIMethod {
        let name = kind.rawValue
        guard let entries = methods[name], entries.count == 1, let entry = entries.first,
              entry.isClassMethod == (kind == .alloc),
              let encoding = entry.encoding, MCLEncoding.allows(encoding, for: kind) else {
            throw LabFailure("PowerUI signature refused. \(line(name, methods: methods))", status: 6)
        }
        return CheckedPowerUIMethod(
            kind: kind, selector: method_getName(entry.method), implementation: method_getImplementation(entry.method),
            signature: MCLEncoding.stripOffsets(encoding)
        )
    }

    private static func methods(on type: AnyClass?) -> [String: [ListedMethod]] {
        var result: [String: [ListedMethod]] = [:]
        var cursor: AnyClass? = type
        while let current: AnyClass = cursor {
            let isClassMethod = class_isMetaClass(current)
            var count: UInt32 = 0
            if let list = class_copyMethodList(current, &count) {
                var declared: [String: [ListedMethod]] = [:]
                for index in 0..<Int(count) {
                    let method: Method = list[index]
                    let name = NSStringFromSelector(method_getName(method))
                    let encoding: UnsafePointer<CChar>? = method_getTypeEncoding(method)
                    declared[name, default: []].append(
                        ListedMethod(method: method, encoding: encoding.map { String(cString: $0) },
                                     isClassMethod: isClassMethod)
                    )
                }
                free(list)
                for (name, methods) in declared where result[name] == nil { result[name] = methods }
            }
            cursor = class_getSuperclass(current)
        }
        return result
    }

    private static func isNSObjectSubclass(_ cls: AnyClass) -> Bool {
        isSubclass(cls, of: NSObject.self)
    }

    private static func isSubclass(_ cls: AnyClass, of ancestor: AnyClass) -> Bool {
        var cursor: AnyClass? = cls
        while let current: AnyClass = cursor {
            if ObjectIdentifier(current) == ObjectIdentifier(ancestor) { return true }
            cursor = class_getSuperclass(current)
        }
        return false
    }
}

private enum ObservedUnsignedMCLHost {
    static func matchesCurrentHost() -> Bool {
        let machine = ProbeEnvironment.machine(profile: [:])
        return machine.modelIdentifier == "Mac16,13"
            && machine.macOSVersion == "27.0"
            && machine.macOSBuild == "26A428"
            && machine.isVirtualMachine == false
    }
}

package struct PowerUIClient {
    fileprivate let object: AnyObject

    package func isSupported(_ method: CheckedPowerUIMethod) throws -> Bool {
        switch method.signature {
        case "B@:":
            typealias Call = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(method.implementation, to: Call.self)(object, method.selector)
        case "c@:":
            typealias Call = @convention(c) (AnyObject, Selector) -> Int8
            return unsafeBitCast(method.implementation, to: Call.self)(object, method.selector) != 0
        default:
            throw rejected(method)
        }
    }

    package func isEnabled(_ method: CheckedPowerUIMethod) throws -> Bool {
        try invokeWithError(method, permitsVoid: false)
    }

    package func enabledRawUInt64(_ method: CheckedPowerUIMethod) throws -> UInt64 {
        guard method.kind == .isEnabled, method.signature == "Q@:^@" else { throw rejected(method) }
        typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> UInt64
        var error: NSError?
        let value = unsafeBitCast(method.implementation, to: Call.self)(object, method.selector, &error)
        try check(error, method: method)
        return value
    }

    package func disable(_ method: CheckedPowerUIMethod) throws {
        guard try invokeWithError(method, permitsVoid: true) else {
            throw LabFailure("PowerUI \(method.kind.rawValue) returned false.")
        }
    }

    package func limit(_ method: CheckedPowerUIMethod) throws -> Int? {
        let imp = method.implementation
        let selector = method.selector
        var error: NSError?
        let result: Int?
        switch method.signature {
        case "c@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Int8
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "C@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> UInt8
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "s@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Int16
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "S@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> UInt16
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "i@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Int32
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "I@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> UInt32
            result = Int(unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "q@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Int64
            result = Int(exactly: unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "Q@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> UInt64
            result = Int(exactly: unsafeBitCast(imp, to: Call.self)(object, selector, &error))
        case "@@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> ObjCResult
            let value = unsafeBitCast(imp, to: Call.self)(object, selector, &error)
            try check(error, method: method)
            guard let value = value else { return nil }
            let returned = value.takeUnretainedValue()
            guard let number = returned as? NSNumber, CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID(),
                  let integer = Int(number.stringValue) else {
                throw LabFailure("PowerUI getMCLLimitWithError: returned an object without an integer limit.", status: 6)
            }
            return integer
        default:
            throw rejected(method)
        }
        try check(error, method: method)
        guard let result = result else { throw LabFailure("PowerUI returned a limit outside Swift Int range.") }
        return result
    }

    package func setLimit(_ percent: Int, method: CheckedPowerUIMethod) throws {
        guard LabCommand.limitPercent.contains(percent) else { throw LabUsageError.invalidPercent }
        let imp = method.implementation
        let selector = method.selector
        var error: NSError?
        let succeeded: Bool
        // Every integer width and return ABI accepted by the guard has its own cast.
        switch method.signature {
        case "B@:c^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int8, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int8(percent), &error)
        case "c@:c^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int8, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int8(percent), &error) != 0
        case "v@:c^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int8, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, Int8(percent), &error)
            succeeded = true
        case "B@:C^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt8, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt8(percent), &error)
        case "c@:C^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt8, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt8(percent), &error) != 0
        case "v@:C^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt8, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, UInt8(percent), &error)
            succeeded = true
        case "B@:s^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int16, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int16(percent), &error)
        case "c@:s^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int16, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int16(percent), &error) != 0
        case "v@:s^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int16, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, Int16(percent), &error)
            succeeded = true
        case "B@:S^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt16, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt16(percent), &error)
        case "c@:S^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt16, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt16(percent), &error) != 0
        case "v@:S^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt16, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, UInt16(percent), &error)
            succeeded = true
        case "B@:i^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int32, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int32(percent), &error)
        case "c@:i^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int32, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int32(percent), &error) != 0
        case "v@:i^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int32, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, Int32(percent), &error)
            succeeded = true
        case "B@:I^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt32, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt32(percent), &error)
        case "c@:I^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt32, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt32(percent), &error) != 0
        case "v@:I^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt32, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, UInt32(percent), &error)
            succeeded = true
        case "B@:q^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int64, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int64(percent), &error)
        case "c@:q^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int64, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, Int64(percent), &error) != 0
        case "v@:q^@":
            typealias Call = @convention(c) (AnyObject, Selector, Int64, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, Int64(percent), &error)
            succeeded = true
        case "B@:Q^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt64, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt64(percent), &error)
        case "c@:Q^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt64, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, UInt64(percent), &error) != 0
        case "v@:Q^@":
            typealias Call = @convention(c) (AnyObject, Selector, UInt64, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, UInt64(percent), &error)
            succeeded = true
        default:
            throw rejected(method)
        }
        try check(error, method: method)
        guard succeeded else { throw LabFailure("PowerUI \(method.kind.rawValue) returned false.") }
    }

    private func invokeWithError(_ method: CheckedPowerUIMethod, permitsVoid: Bool) throws -> Bool {
        let imp = method.implementation
        let selector = method.selector
        var error: NSError?
        let succeeded: Bool
        switch method.signature {
        case "B@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Bool
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, &error)
        case "c@:^@":
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Int8
            succeeded = unsafeBitCast(imp, to: Call.self)(object, selector, &error) != 0
        case "v@:^@" where permitsVoid:
            typealias Call = @convention(c) (AnyObject, Selector, ErrorOut) -> Void
            unsafeBitCast(imp, to: Call.self)(object, selector, &error)
            succeeded = true
        default:
            throw rejected(method)
        }
        try check(error, method: method)
        return succeeded
    }

    private func check(_ error: NSError?, method: CheckedPowerUIMethod) throws {
        if let error = error {
            throw LabFailure("PowerUI \(method.kind.rawValue) reported \(error.domain) (\(error.code)): \(error.localizedDescription)")
        }
    }

    private func rejected(_ method: CheckedPowerUIMethod) -> LabFailure {
        LabFailure("PowerUI signature refused. \(method.kind.rawValue) encoding=\(method.signature)", status: 6)
    }
}
