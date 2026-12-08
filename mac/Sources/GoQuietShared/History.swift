import Foundation

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var startedAt: Double
    public var plannedEnd: Double
    /// nil while the session is still running.
    public var endedAt: Double?
    public var endedEarly: Bool = false
    /// The "you're back" screen has been shown for this one.
    public var seen: Bool = false

    public init(id: String, startedAt: Double, plannedEnd: Double) {
        self.id = id; self.startedAt = startedAt; self.plannedEnd = plannedEnd
    }
    public var completed: Bool { endedAt != nil && !endedEarly }
    public var minutes: Int { max(1, Int((((endedAt ?? plannedEnd) - startedAt) / 60).rounded())) }
}

public enum Stats {
    /// Days in a row with at least one session seen through to the end.
    /// Today not being done yet does not break the streak.
    public static func streak(_ entries: [HistoryEntry], now: Date, calendar: Calendar = .current) -> Int {
        let days = Set(entries.filter(\.completed).map {
            calendar.startOfDay(for: Date(timeIntervalSince1970: $0.endedAt!))
        })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        var n = 0
        while days.contains(day) { n += 1; day = calendar.date(byAdding: .day, value: -1, to: day)! }
        return n
    }

    public static func totalMinutes(_ entries: [HistoryEntry]) -> Int {
        entries.filter { $0.endedAt != nil }.reduce(0) { $0 + $1.minutes }
    }

    /// The next 08:00. If that is less than half an hour away, the one after.
    public static func nextEightAM(after now: Date, calendar: Calendar = .current) -> Date {
        let eight = DateComponents(hour: 8, minute: 0, second: 0)
        var next = calendar.nextDate(after: now, matching: eight, matchingPolicy: .nextTime)!
        if next.timeIntervalSince(now) < 30 * 60 {
            next = calendar.nextDate(after: next, matching: eight, matchingPolicy: .nextTime)!
        }
        return next
    }
}

/// Reconcile the local history with what the helper says. Pure, so it can be tested.
public enum HistoryLogic {
    public static func merge(_ entries: [HistoryEntry], status: HelperStatus) -> [HistoryEntry] {
        var out = entries
        if let s = status.session, !out.contains(where: { $0.id == s.id }) {
            out.append(HistoryEntry(id: s.id, startedAt: s.startedAt, plannedEnd: s.endsAt))
        }
        for i in out.indices where out[i].endedAt == nil && out[i].id != status.session?.id {
            // The helper no longer has it. Either it ran to its end (perhaps while
            // the app was quit or the Mac was rebooting) or it was cut short.
            out[i].endedAt = min(out[i].plannedEnd, status.now)
            out[i].endedEarly = status.now < out[i].plannedEnd - 5
        }
        return out
    }
}
