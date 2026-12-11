import Foundation

public struct DepartureSchedule: Codable, Equatable {
    public struct Occurrence: Codable, Equatable {
        public let scheduleID: UUID
        public let startsAt: Date
        public let departure: Date
    }

    public let id: UUID
    public let weekdays: Set<Int>
    public let hour: Int
    public let minute: Int
    public let timeZoneIdentifier: String
    public let leadMinutes: Int
    public let enabledAt: Date

    /// Weekdays follow Calendar's numbering, with Sunday equal to 1.
    public init(id: UUID = UUID(), weekdays: Set<Int>, hour: Int, minute: Int, timeZoneIdentifier: String,
                leadMinutes: Int, enabledAt: Date) {
        self.id = id
        self.weekdays = weekdays
        self.hour = hour
        self.minute = minute
        self.timeZoneIdentifier = timeZoneIdentifier
        self.leadMinutes = leadMinutes
        self.enabledAt = enabledAt
    }

    public var isValid: Bool {
        !weekdays.isEmpty && weekdays.allSatisfy { (1...7).contains($0) } && (0...23).contains(hour) &&
            (0...59).contains(minute) && (15...480).contains(leadMinutes) &&
            TimeZone(identifier: timeZoneIdentifier) != nil && enabledAt.timeIntervalSinceReferenceDate.isFinite
    }

    /// Gives a time-only picker a date on which the configured wall time exists.
    public func dateForTimePicker(near reference: Date) -> Date? {
        guard isValid, reference.timeIntervalSinceReferenceDate.isFinite,
              let zone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.startOfDay(for: reference)
        return calendar.nextDate(after: start.addingTimeInterval(-1),
                                 matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .strict, repeatedTimePolicy: .first)
    }

    /// Returns an open window, or the latest expired occurrence from today or yesterday.
    public func occurrence(near now: Date) -> Occurrence? {
        guard isValid, now >= enabledAt, let zone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        let occurrences = (-1...1).compactMap { offset -> Occurrence? in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let departure = calendar.nextDate(
                      after: day.addingTimeInterval(-1), matching: DateComponents(hour: hour, minute: minute, second: 0),
                      matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first,
                      direction: .forward
                  ), calendar.isDate(departure, inSameDayAs: day), departure >= enabledAt else { return nil }
            return Occurrence(scheduleID: id, startsAt: departure.addingTimeInterval(-Double(leadMinutes * 60)),
                              departure: departure)
        }
        return occurrences.first { $0.startsAt <= now && now < $0.departure } ??
            occurrences.last { $0.departure <= now }
    }
}
