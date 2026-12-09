import Foundation

public struct ProbeReport: Codable, Equatable {
    public let machine: MachineInfo
    public let battery: BatterySnapshot?
    public let rawBatteryProperties: [String: PropertyValue]
    public let pmsetBattery: CommandOutput
    public let pmsetBatteryLimit: CommandOutput
    public let smcCandidates: [RouteCandidate]
    public let nativeLimit: NativeLimitPresence
    public let shortcutsAvailable: Bool
    public let namedConflicts: [String]
    public let verdicts: [String]

    public init(
        machine: MachineInfo,
        battery: BatterySnapshot?,
        rawBatteryProperties: [String: PropertyValue],
        pmsetBattery: CommandOutput,
        pmsetBatteryLimit: CommandOutput,
        smcCandidates: [RouteCandidate],
        nativeLimit: NativeLimitPresence,
        shortcutsAvailable: Bool,
        namedConflicts: [String],
        verdicts: [String]
    ) {
        self.machine = machine
        self.battery = battery
        self.rawBatteryProperties = rawBatteryProperties
        self.pmsetBattery = pmsetBattery
        self.pmsetBatteryLimit = pmsetBatteryLimit
        self.smcCandidates = smcCandidates
        self.nativeLimit = nativeLimit
        self.shortcutsAvailable = shortcutsAvailable
        self.namedConflicts = namedConflicts
        self.verdicts = verdicts
    }
}

public struct MachineInfo: Codable, Equatable {
    public let modelIdentifier: String?
    public let chipBrand: String?
    public let macOSVersion: String?
    public let macOSBuild: String?
    public let systemFirmwareVersion: String?
    public let isVirtualMachine: Bool?

    public init(
        modelIdentifier: String?, chipBrand: String?, macOSVersion: String?,
        macOSBuild: String?, systemFirmwareVersion: String?, isVirtualMachine: Bool?
    ) {
        self.modelIdentifier = modelIdentifier
        self.chipBrand = chipBrand
        self.macOSVersion = macOSVersion
        self.macOSBuild = macOSBuild
        self.systemFirmwareVersion = systemFirmwareVersion
        self.isVirtualMachine = isVirtualMachine
    }
}

public struct CommandOutput: Codable, Equatable {
    public let stdout: String
    public let stderr: String
    /// Nil if the command could not launch.
    public let exitCode: Int32?

    public init(stdout: String, stderr: String, exitCode: Int32?) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public struct NativeLimitPresence: Codable, Equatable {
    public let frameworkLoaded: Bool
    public let classExists: Bool
    public let respondingSelectors: [String]
    public let instanceSelectorCandidates: [String]
    public let classSelectorCandidates: [String]
    public let candidateClasses: [String: Bool]
    public let classDetails: [String: NativeClassDetails]?

    public init(
        frameworkLoaded: Bool, classExists: Bool, respondingSelectors: [String],
        instanceSelectorCandidates: [String] = [], classSelectorCandidates: [String] = [],
        candidateClasses: [String: Bool] = [:], classDetails: [String: NativeClassDetails]? = nil
    ) {
        self.frameworkLoaded = frameworkLoaded
        self.classExists = classExists
        self.respondingSelectors = respondingSelectors
        self.instanceSelectorCandidates = instanceSelectorCandidates
        self.classSelectorCandidates = classSelectorCandidates
        self.candidateClasses = candidateClasses
        self.classDetails = classDetails
    }

    private enum CodingKeys: String, CodingKey {
        case frameworkLoaded, classExists, respondingSelectors
        case instanceSelectorCandidates, classSelectorCandidates, candidateClasses, classDetails
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            frameworkLoaded: try values.decode(Bool.self, forKey: .frameworkLoaded),
            classExists: try values.decode(Bool.self, forKey: .classExists),
            respondingSelectors: try values.decode([String].self, forKey: .respondingSelectors),
            instanceSelectorCandidates: try values.decodeIfPresent([String].self, forKey: .instanceSelectorCandidates) ?? [],
            classSelectorCandidates: try values.decodeIfPresent([String].self, forKey: .classSelectorCandidates) ?? [],
            candidateClasses: try values.decodeIfPresent([String: Bool].self, forKey: .candidateClasses) ?? [:],
            classDetails: try values.decodeIfPresent([String: NativeClassDetails].self, forKey: .classDetails)
        )
    }
}

public struct NativeClassDetails: Codable, Equatable {
    public let superclass: String?
    public let protocols: [String]
    public let initializers: [String]
    public let selectorEncodings: [String: String]

    public init(
        superclass: String? = nil, protocols: [String] = [],
        initializers: [String] = [], selectorEncodings: [String: String] = [:]
    ) {
        self.superclass = superclass
        self.protocols = protocols
        self.initializers = initializers
        self.selectorEncodings = selectorEncodings
    }

    private enum CodingKeys: String, CodingKey {
        case superclass, protocols, initializers, selectorEncodings
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            superclass: try values.decodeIfPresent(String.self, forKey: .superclass),
            protocols: try values.decodeIfPresent([String].self, forKey: .protocols) ?? [],
            initializers: try values.decodeIfPresent([String].self, forKey: .initializers) ?? [],
            selectorEncodings: try values.decodeIfPresent([String: String].self, forKey: .selectorEncodings) ?? [:]
        )
    }
}

public struct ProbeError: Codable, Equatable {
    public enum Source: String, Codable {
        case ioKit
        case smc
        case probe
    }

    public let source: Source
    public let code: Int64?
    public let message: String

    public init(source: Source, code: Int64? = nil, message: String) {
        self.source = source
        self.code = code
        self.message = message
    }
}

public struct RouteCandidate: Codable, Equatable {
    public enum Status: String, Codable {
        case present
        case zeroSize
        case notFound
        case notPrivileged
        case error
    }

    public let key: String
    public let status: Status
    public let size: UInt32?
    public let type: String?
    public let valueHex: String?
    public let infoError: ProbeError?
    public let valueError: ProbeError?

    public init(
        key: String, status: Status, size: UInt32? = nil, type: String? = nil, valueHex: String? = nil,
        infoError: ProbeError? = nil, valueError: ProbeError? = nil
    ) {
        self.key = key
        self.status = status
        self.size = size
        self.type = type
        self.valueHex = valueHex
        self.infoError = infoError
        self.valueError = valueError
    }
}

/// A selected registry property with a natural JSON representation.
public enum PropertyValue: Codable, Equatable {
    case bool(Bool)
    case integer(Int64)
    case unsignedInteger(UInt64)
    case number(Double)
    case string(String)
    case array([PropertyValue])
    case object([String: PropertyValue])
    case null

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? value.decode(Int64.self) {
            self = .integer(integer)
        } else if let unsigned = try? value.decode(UInt64.self) {
            self = .unsignedInteger(unsigned)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([PropertyValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: PropertyValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .bool(let bool): try value.encode(bool)
        case .integer(let integer): try value.encode(integer)
        case .unsignedInteger(let unsigned): try value.encode(unsigned)
        case .number(let number): try value.encode(number)
        case .string(let string): try value.encode(string)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        case .null: try value.encodeNil()
        }
    }
}
