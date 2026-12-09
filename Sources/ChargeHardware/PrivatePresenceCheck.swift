import ChargeCore
import Darwin
import Foundation

enum PrivatePresenceCheck {
    static func run(
        frameworkExecutable: String = "/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI"
    ) -> NativeLimitPresence {
        // VERIFY-ON-MAC: Confirm the framework executable path and runtime visibility of its class.
        guard let handle = dlopen(frameworkExecutable, RTLD_LAZY | RTLD_LOCAL) else {
            return NativeLimitPresence(frameworkLoaded: false, classExists: false, respondingSelectors: [])
        }
        defer { _ = dlclose(handle) }

        let clientClass: AnyClass? = NSClassFromString("PowerUISmartChargeClient")
        var matches: [String] = []
        if let clientType = clientClass as? NSObject.Type {
            let selectors = ["setMCLLimit:", "isMCLSupported", "currentMCLLimit"]
            matches = selectors.filter { clientType.instancesRespond(to: NSSelectorFromString($0)) }
        }
        return NativeLimitPresence(
            frameworkLoaded: true, classExists: clientClass != nil, respondingSelectors: matches
        )
    }
}
