import Foundation
import ReviewCore

/// Fake requests for working on the UI. Launch with `make demo`.
enum DemoData {
    static var requests: [ReviewRequest] {
        func ago(_ hours: Double) -> Date { .now.addingTimeInterval(-hours * 3600) }
        func url(_ path: String) -> URL { URL(string: "https://github.com/\(path)")! }

        return [
            ReviewRequest(
                id: "1", number: 482, title: "Migrate billing webhooks to the new queue", url: url("acme/api/pull/482"),
                repository: "acme/api", author: "alice", additions: 412, deletions: 120, ci: .success,
                kind: .direct, requestedAt: ago(70)),
            ReviewRequest(
                id: "2", number: 91, title: "Fix flaky login test", url: url("acme/web/pull/91"),
                repository: "acme/web", author: "bob", additions: 12, deletions: 4, ci: .failure, hasConflicts: true,
                kind: .direct, requestedAt: ago(5)),
            ReviewRequest(
                id: "5", number: 310, title: "Refactor auth middleware", url: url("acme/api/pull/310"),
                repository: "acme/api", author: "dave", additions: 220, deletions: 180, ci: .success,
                kind: .direct, requestedAt: ago(30)),
            ReviewRequest(
                id: "3", number: 1204, title: "Bump dependencies", url: url("acme/web/pull/1204"),
                repository: "acme/web", author: "renovate", additions: 30, deletions: 30, ci: .pending,
                decision: .approved, kind: .team(["Frontend"]), requestedAt: ago(26)),
            ReviewRequest(
                id: "4", number: 77, title: "WIP: new onboarding flow", url: url("acme/mobile/pull/77"),
                repository: "acme/mobile", author: "carol", isDraft: true, additions: 900, deletions: 15,
                kind: .team(["Mobile", "Design"]), requestedAt: ago(0.3)),
        ]
    }

    /// Snoozes "Refactor auth middleware" so the Snoozed section shows up.
    static func attention(for requests: [ReviewRequest]) -> AttentionState {
        let snoozed = requests.filter { $0.id == "5" }
        return AttentionState(snoozes: Dictionary(uniqueKeysWithValues: snoozed.map {
            (Attention.key(for: $0), SnoozeOption.tomorrow.endDate(from: .now))
        }))
    }
}
