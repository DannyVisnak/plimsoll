package struct SMCHoldEvidence: Encodable {
    package struct Host: Encodable {
        let modelIdentifier: String?
        let macOSVersion: String?
        let macOSBuild: String?
        let isVirtualMachine: Bool?

        package init(modelIdentifier: String?, macOSVersion: String?, macOSBuild: String?, isVirtualMachine: Bool?) {
            self.modelIdentifier = modelIdentifier
            self.macOSVersion = macOSVersion
            self.macOSBuild = macOSBuild
            self.isVirtualMachine = isVirtualMachine
        }

        var identifiesPhysicalConfiguration: Bool {
            modelIdentifier?.isEmpty == false && macOSVersion?.isEmpty == false &&
                macOSBuild?.isEmpty == false && isVirtualMachine == false
        }
    }

    private enum StopReason: String, Encodable {
        case timeUp, signal, clockGap, failure
    }

    let schemaVersion = 1
    let host: Host
    let requestedSeconds: Int
    private let stopReason: StopReason
    let chargingStopped: Bool
    let chargingResumed: Bool
    let restoreVerified: Bool
    let recoveryRecordRemoved: Bool
    let observationsComplete: Bool

    package init(host: Host, requestedSeconds: Int, result: HoldResult) {
        self.host = host
        self.requestedSeconds = requestedSeconds
        switch result.stop {
        case .timeUp: stopReason = .timeUp
        case .signal: stopReason = .signal
        case .clockGap: stopReason = .clockGap
        case .failure: stopReason = .failure
        }
        chargingStopped = result.chargingStopped
        chargingResumed = result.chargingResumed
        restoreVerified = result.restore.verified
        recoveryRecordRemoved = result.restore.recordRemoved
        observationsComplete = result.qualificationExitStatus == 0 && host.identifiesPhysicalConfiguration
    }
}
