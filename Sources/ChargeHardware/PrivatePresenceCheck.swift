import ChargeCore
import Darwin
import Foundation
import ObjectiveC

enum PrivatePresenceCheck {
    private static let clientClassName: String = "PowerUISmartChargeClient"
    private static let managerClassName: String = "PowerUISmartChargeManager"
    private static let otherClassNames: [String] = ["PowerUIMCLClient", "PowerUIChargeLimitClient"]
    private static let legacySelectors: [String] = ["setMCLLimit:", "isMCLSupported", "currentMCLLimit"]
    private static let selectorKeywords: [String] = ["mcl", "limit", "chargelimit", "topoff", "smartcharg", "manualcharge"]

    static func run(
        frameworkExecutable: String = "/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI"
    ) -> NativeLimitPresence {
        // VERIFY-ON-MAC: Confirm the framework executable path and runtime visibility of its class.
        guard let handle = dlopen(frameworkExecutable, RTLD_LAZY | RTLD_LOCAL) else {
            return NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: [])
        }
        defer { _ = dlclose(handle) }

        let clientClass: AnyClass? = NSClassFromString(clientClassName)
        let managerClass: AnyClass? = NSClassFromString(managerClassName)
        var candidateClasses: [String: Bool] = [
            clientClassName: clientClass != nil, managerClassName: managerClass != nil
        ]
        for name in otherClassNames {
            candidateClasses[name] = NSClassFromString(name) != nil
        }

        var classDetails: [String: NativeClassDetails] = [:]
        if let manager: AnyClass = managerClass {
            classDetails[managerClassName] = inspect(manager, legacyNames: []).metadata
        }
        guard let client: AnyClass = clientClass else {
            return NativeLimitPresence(
                frameworkLoaded: true, classExists: false, respondingSelectors: [],
                candidateClasses: candidateClasses, classDetails: classDetails
            )
        }

        let clientDetails = inspect(client, legacyNames: legacySelectors)
        classDetails[clientClassName] = clientDetails.metadata
        return NativeLimitPresence(
            frameworkLoaded: true, classExists: true,
            respondingSelectors: clientDetails.legacy,
            instanceSelectorCandidates: clientDetails.instanceCandidates,
            classSelectorCandidates: clientDetails.classCandidates,
            candidateClasses: candidateClasses, classDetails: classDetails
        )
    }

    static func selectorCandidates(from names: [String]) -> [String] {
        let matches: [String] = names.filter { (name: String) -> Bool in
            let lower: String = name.lowercased()
            return selectorKeywords.contains { (keyword: String) -> Bool in lower.contains(keyword) }
        }
        return Array(Set(matches).sorted().prefix(80))
    }

    static func isSetterCandidate(_ selector: String) -> Bool {
        selector.hasPrefix("set")
    }

    private static func inspect(_ cls: AnyClass, legacyNames: [String]) -> (
        metadata: NativeClassDetails, legacy: [String], instanceCandidates: [String], classCandidates: [String]
    ) {
        let instanceMethods = methodEncodings(on: cls)
        let metaclass: AnyClass? = object_getClass(cls)
        let classMethods: [String: String] = metaclass.map { (type: AnyClass) -> [String: String] in
            methodEncodings(on: type)
        } ?? [:]

        let superclass: AnyClass? = class_getSuperclass(cls)
        var ancestor: AnyClass? = superclass
        var legacy: [String: String] = instanceMethods.filter { legacyNames.contains($0.key) }
        while let type: AnyClass = ancestor, legacy.count < legacyNames.count {
            let methods = methodEncodings(on: type)
            for name in legacyNames where legacy[name] == nil {
                legacy[name] = methods[name]
            }
            ancestor = class_getSuperclass(type)
        }

        return (
            metadata: metadata(
                superclass: superclass.map { (type: AnyClass) -> String in String(cString: class_getName(type)) },
                protocols: protocolNames(on: cls), instanceMethods: instanceMethods, classMethods: classMethods,
                inheritedCandidates: legacy
            ),
            legacy: legacyNames.filter { legacy[$0] != nil },
            instanceCandidates: selectorCandidates(from: Array(instanceMethods.keys)),
            classCandidates: selectorCandidates(from: Array(classMethods.keys))
        )
    }

    static func metadata(
        superclass: String?, protocols: [String], instanceMethods: [String: String],
        classMethods: [String: String], inheritedCandidates: [String: String]
    ) -> NativeClassDetails {
        let instanceInitializers = instanceMethods.keys.filter { $0.hasPrefix("init") }
        let classInitializers = classMethods.keys.filter { (name: String) -> Bool in
            name.hasPrefix("shared") || name.hasPrefix("default") || name.hasPrefix("new") ||
                name.contains("Client") || name.contains("Manager")
        }
        let initializers: [String] = Set(instanceInitializers + classInitializers).sorted()

        let candidates = Set(
            selectorCandidates(from: Array(instanceMethods.keys)) + selectorCandidates(from: Array(classMethods.keys))
        )
        var encodings: [String: String] = [:]
        let names = initializers + inheritedCandidates.keys.sorted() + candidates.sorted()
        for name in names {
            if encodings.count >= 120 { break }
            let encoding = instanceMethods[name] ?? inheritedCandidates[name] ?? classMethods[name]
            if let encoding = encoding, !encoding.isEmpty {
                encodings[name] = encoding
            }
        }

        return NativeClassDetails(
            superclass: superclass, protocols: Set(protocols).sorted(), initializers: initializers,
            selectorEncodings: encodings
        )
    }

    private static func methodEncodings(on cls: AnyClass) -> [String: String] {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return [:] }
        defer { free(methods) }

        var encodings: [String: String] = [:]
        for index in 0..<Int(count) {
            let method: Method = methods[index]
            // Objective-C method arguments include the implicit receiver and selector.
            guard method_getNumberOfArguments(method) >= 2 else { continue }
            let selector: Selector = method_getName(method)
            let name = NSStringFromSelector(selector)
            let encoding: UnsafePointer<CChar>? = method_getTypeEncoding(method)
            if encodings[name] == nil {
                encodings[name] = encoding.map { String(cString: $0) } ?? ""
            }
        }
        return encodings
    }

    private static func protocolNames(on cls: AnyClass) -> [String] {
        var count: UInt32 = 0
        guard let protocols = class_copyProtocolList(cls, &count) else { return [] }
        defer { free(UnsafeMutableRawPointer(protocols)) }

        var names: [String] = []
        for index in 0..<Int(count) {
            names.append(String(cString: protocol_getName(protocols[index])))
        }
        return names
    }
}
