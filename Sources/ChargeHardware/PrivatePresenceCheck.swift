import ChargeCore
import Darwin
import Foundation
import ObjectiveC

enum PrivatePresenceCheck {
    private static let clientClassName: String = "PowerUISmartChargeClient"
    private static let otherClassNames: [String] = [
        "PowerUIMCLClient", "PowerUIChargeLimitClient", "PowerUISmartChargeManager"
    ]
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
        var candidateClasses: [String: Bool] = [clientClassName: clientClass != nil]
        for name in otherClassNames {
            candidateClasses[name] = NSClassFromString(name) != nil
        }
        guard let cls: AnyClass = clientClass else {
            return NativeLimitPresence(
                frameworkLoaded: true, classExists: false, respondingSelectors: [], candidateClasses: candidateClasses
            )
        }

        let instanceNames: [String] = methodNames(on: cls)
        let metaclass: AnyClass? = object_getClass(cls)
        let classNames: [String] = metaclass.map { (type: AnyClass) -> [String] in methodNames(on: type) } ?? []

        // The legacy presence checks include inherited instance methods.
        var inheritedNames: Set<String> = Set(instanceNames)
        var superclass: AnyClass? = class_getSuperclass(cls)
        while let type: AnyClass = superclass {
            inheritedNames.formUnion(methodNames(on: type))
            superclass = class_getSuperclass(type)
        }

        return NativeLimitPresence(
            frameworkLoaded: true, classExists: true,
            respondingSelectors: legacySelectors.filter { inheritedNames.contains($0) },
            instanceSelectorCandidates: selectorCandidates(from: instanceNames),
            classSelectorCandidates: selectorCandidates(from: classNames),
            candidateClasses: candidateClasses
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

    private static func methodNames(on cls: AnyClass) -> [String] {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return [] }
        defer { free(methods) }

        var names: [String] = []
        for index in 0..<Int(count) {
            let method: Method = methods[index]
            // Objective-C method arguments include the implicit receiver and selector.
            guard method_getNumberOfArguments(method) >= 2 else { continue }
            let selector: Selector = method_getName(method)
            names.append(NSStringFromSelector(selector))
        }
        return names
    }
}
