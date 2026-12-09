import Foundation

public struct OvershootTracker {
    public struct Sample {
        public let timestamp: Date
        public let state: HoldAssessment
        public let percent: Int?
        public let limit: Int?

        public init(timestamp: Date, state: HoldAssessment, percent: Int?, limit: Int?) {
            self.timestamp = timestamp
            self.state = state
            self.percent = percent
            self.limit = limit
        }
    }

    public enum Event: Equatable {
        case overshootStarted(percent: Int, limit: Int)
        case overshootEnded(peakPercent: Int, durationSeconds: TimeInterval)
        case limitChanged(old: Int?, new: Int?)
        case stateChanged
    }

    private enum LimitObservation {
        case unobserved
        case observed(Int?)
    }

    private struct Overshoot {
        let started: Date
        var peakPercent: Int
    }

    private var previousState: HoldAssessment?
    private var previousLimit: LimitObservation = .unobserved
    private var overshoot: Overshoot?

    public init() {}

    public mutating func record(_ sample: Sample) -> [Event] {
        let previous = previousState
        previousState = sample.state
        var events: [Event] = []

        switch sample.state {
        case .unknown(reason: .limitUnavailable), .unknown(reason: .invalidLimit):
            break
        default:
            if case .observed(let old) = previousLimit, old != sample.limit {
                events.append(.limitChanged(old: old, new: sample.limit))
            }
            previousLimit = .observed(sample.limit)
        }

        switch sample.state {
        case .aboveLimitNotCharging, .chargingPastLimit:
            if let percent = sample.percent, let limit = sample.limit {
                if let active = overshoot {
                    overshoot?.peakPercent = max(active.peakPercent, percent)
                } else {
                    overshoot = Overshoot(started: sample.timestamp, peakPercent: percent)
                    if previous != nil {
                        events.append(.overshootStarted(percent: percent, limit: limit))
                    }
                }
            }
        case .unknown:
            break
        default:
            if let active = overshoot {
                events.append(.overshootEnded(
                    peakPercent: active.peakPercent,
                    durationSeconds: max(0, sample.timestamp.timeIntervalSince(active.started))
                ))
                overshoot = nil
            }
        }

        if let previous = previous, previous != sample.state { events.append(.stateChanged) }
        return events
    }
}
