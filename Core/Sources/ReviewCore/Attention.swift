import Foundation

public struct AttentionSettings: Sendable {
    public var includeTeamRequests: Bool
    /// Nil turns reminders off.
    public var remindAfter: TimeInterval?
    /// Requests waiting longer than this are set aside: no badge, no notifications. Nil never.
    public var hideAfter: TimeInterval?

    public init(includeTeamRequests: Bool, remindAfter: TimeInterval?, hideAfter: TimeInterval? = nil) {
        self.includeTeamRequests = includeTeamRequests
        self.remindAfter = remindAfter
        self.hideAfter = hideAfter
    }
}

/// What we remember between fetches to decide when to nudge you.
public struct AttentionState: Equatable, Sendable {
    /// Nil until the first fetch, so launching doesn't announce every open request as new.
    public var knownIDs: Set<String>?
    public var remindedKeys: Set<String>
    /// When each snooze ends, keyed by `Attention.key(for:)`, or by `foreverKey(for:)` for team
    /// requests snoozed forever. Forever is `Date.distantFuture`.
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
    case oneHour, tomorrow, forever

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .oneHour: "For 1 hour"
        case .tomorrow: "Until tomorrow"
        case .forever: "Forever"
        }
    }

    /// Tomorrow means the start of the next workday, 9:00, not 24 hours from now.
    public func endDate(from now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .oneHour:
            return now.addingTimeInterval(3600)
        case .tomorrow:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)!
        case .forever:
            return .distantFuture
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

    /// A team request snoozed forever stays hidden when the team is re-requested: it's someone
    /// else's review. It comes back only if you're asked directly, which this key ignores.
    public static func foreverKey(for request: ReviewRequest) -> String {
        "\(request.id)@forever"
    }

    /// Where to store a snooze of `request`.
    public static func snoozeKey(for request: ReviewRequest, _ option: SnoozeOption) -> String {
        option == .forever && !request.isDirect ? foreverKey(for: request) : key(for: request)
    }

    /// When the request's snooze ends (`distantFuture` for forever), or nil if it isn't snoozed.
    public static func snoozeEnd(for request: ReviewRequest, in state: AttentionState) -> Date? {
        state.snoozes[key(for: request)] ?? (request.isDirect ? nil : state.snoozes[foreverKey(for: request)])
    }

    public static func isSnoozed(_ request: ReviewRequest, in state: AttentionState) -> Bool {
        snoozeEnd(for: request, in: state) != nil
    }

    /// Waiting so long that nobody is going to review it (often abandoned PRs). A re-request
    /// restarts the wait, so it comes back when someone asks again.
    public static func isStale(_ request: ReviewRequest, settings: AttentionSettings, now: Date) -> Bool {
        guard let hideAfter = settings.hideAfter, request.requestedAt != nil else { return false }
        return waited(request, now) > hideAfter
    }

    /// Whether a request counts in the badge and can notify. Drafts aren't ready for review yet.
    public static func needsAttention(
        _ request: ReviewRequest, settings: AttentionSettings, state: AttentionState, now: Date = .now
    ) -> Bool {
        !request.isDraft
            && (request.isDirect || settings.includeTeamRequests)
            && !isSnoozed(request, in: state)
            && !isStale(request, settings: settings, now: now)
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
            // Unless it went stale meanwhile: then it's set aside like the others.
            if !isStale(request, settings: settings, now: now) { nudges.append(.snoozeEnded(request)) }
            // "It's back" stands in for a reminder that's already due, so you don't get both.
            if let remindAfter = settings.remindAfter, waited(request, now) >= remindAfter {
                state.remindedKeys.insert(key)
            }
        }

        let attention = requests.filter { needsAttention($0, settings: settings, state: state, now: now) }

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

        // Forget requests that are gone or were re-requested (their key changed), and forever
        // snoozes of PRs that are gone or now ask you directly.
        let live = Set(requests.map(key(for:)) + requests.filter { !$0.isDirect }.map(foreverKey(for:)))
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
