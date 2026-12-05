import Foundation

public struct AttentionSettings: Sendable {
    public var includeTeamRequests: Bool
    /// Nil turns reminders off.
    public var remindAfter: TimeInterval?

    public init(includeTeamRequests: Bool, remindAfter: TimeInterval?) {
        self.includeTeamRequests = includeTeamRequests
        self.remindAfter = remindAfter
    }
}

/// What we remember between fetches to decide when to nudge you.
public struct AttentionState: Equatable, Sendable {
    /// Nil until the first fetch, so launching doesn't announce every open request as new.
    public var knownIDs: Set<String>?
    public var remindedKeys: Set<String>
    /// When each snooze ends, keyed by `Attention.key(for:)`.
    public var snoozes: [String: Date]

    public init(knownIDs: Set<String>? = nil, remindedKeys: Set<String> = [], snoozes: [String: Date] = [:]) {
        self.knownIDs = knownIDs
        self.remindedKeys = remindedKeys
        self.snoozes = snoozes
    }
}

public enum Nudge: Equatable, Sendable {
    case newRequest(ReviewRequest)
    case reminder(ReviewRequest)
    case snoozeEnded(ReviewRequest)
}

public enum SnoozeOption: String, CaseIterable, Identifiable, Sendable {
    case threeHours, tomorrow, monday

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .threeHours: "For 3 hours"
        case .tomorrow: "Until tomorrow 9:00"
        case .monday: "Until Monday 9:00"
        }
    }

    public func endDate(from now: Date, calendar: Calendar = .current) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        switch self {
        case .threeHours:
            return now.addingTimeInterval(3 * 3600)
        case .tomorrow:
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)!
        case .monday:
            // Searching from the end of today means "Monday" is never today, even early on a Monday.
            return calendar.nextDate(
                after: tomorrow.addingTimeInterval(-1),
                matching: DateComponents(hour: 9, minute: 0, weekday: 2),
                matchingPolicy: .nextTime)!
        }
    }
}

/// Rules for what counts in the badge and when a review request deserves a nudge.
public enum Attention {
    /// Identifies one review request on a PR. It includes the request time, so a
    /// re-request (usually after new commits) gets a fresh reminder and ends any snooze.
    public static func key(for request: ReviewRequest) -> String {
        "\(request.id)@\(request.requestedAt?.timeIntervalSince1970 ?? 0)"
    }

    public static func isSnoozed(_ request: ReviewRequest, in state: AttentionState) -> Bool {
        state.snoozes[key(for: request)] != nil
    }

    /// Whether a request counts in the badge and can notify. Drafts aren't ready for review yet.
    public static func needsAttention(_ request: ReviewRequest, settings: AttentionSettings, state: AttentionState) -> Bool {
        !request.isDraft
            && (request.isDirect || settings.includeTeamRequests)
            && !isSnoozed(request, in: state)
    }

    /// Run after every fetch: ends snoozes that are due, then decides what to notify about.
    public static func evaluate(
        _ requests: [ReviewRequest], state: inout AttentionState, settings: AttentionSettings, now: Date
    ) -> [Nudge] {
        var nudges: [Nudge] = []

        for request in requests {
            let key = key(for: request)
            guard let end = state.snoozes[key], end <= now else { continue }
            state.snoozes[key] = nil
            // Always nudge, even for team requests: you snoozed it, so you care about it.
            nudges.append(.snoozeEnded(request))
            // "It's back" stands in for a reminder that's already due, so you don't get both.
            if let remindAfter = settings.remindAfter, waited(request, now) >= remindAfter {
                state.remindedKeys.insert(key)
            }
        }

        let attention = requests.filter { needsAttention($0, settings: settings, state: state) }

        if let knownIDs = state.knownIDs {
            nudges += attention.filter { !knownIDs.contains($0.id) }.map(Nudge.newRequest)
        }
        state.knownIDs = Set(requests.map(\.id))

        if let remindAfter = settings.remindAfter {
            for request in attention where waited(request, now) >= remindAfter {
                if state.remindedKeys.insert(key(for: request)).inserted {
                    nudges.append(.reminder(request))
                }
            }
        }

        // Forget requests that are gone or were re-requested (their key changed).
        let live = Set(requests.map(key(for:)))
        state.remindedKeys.formIntersection(live)
        state.snoozes = state.snoozes.filter { live.contains($0.key) }
        return nudges
    }

    /// Compact age like "5m", "3h", "2d".
    public static func waitingLabel(since date: Date?, now: Date) -> String {
        guard let date else { return "–" }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m"
        case ..<(60 * 24): return "\(minutes / 60)h"
        default: return "\(minutes / (60 * 24))d"
        }
    }

    private static func waited(_ request: ReviewRequest, _ now: Date) -> TimeInterval {
        request.requestedAt.map { now.timeIntervalSince($0) } ?? 0
    }
}
