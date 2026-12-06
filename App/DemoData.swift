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
                kind: .direct, requestedAt: ago(70), headSHA: "a1"),
            ReviewRequest(
                id: "2", number: 91, title: "Fix flaky login test", url: url("acme/web/pull/91"),
                repository: "acme/web", author: "bob", additions: 12, deletions: 4, ci: .failure, hasConflicts: true,
                kind: .direct, requestedAt: ago(5), headSHA: "b2"),
            ReviewRequest(
                id: "5", number: 310, title: "Refactor auth middleware", url: url("acme/api/pull/310"),
                repository: "acme/api", author: "dave", additions: 220, deletions: 180, ci: .success,
                kind: .direct, requestedAt: ago(30)),
            ReviewRequest(
                id: "3", number: 1204, title: "Bump dependencies", url: url("acme/web/pull/1204"),
                repository: "acme/web", author: "renovate", additions: 30, deletions: 30, ci: .pending,
                decision: .approved, kind: .team(["Frontend"]), requestedAt: ago(26), headSHA: "c3"),
            ReviewRequest(
                id: "9", number: 12, title: "Experimental GraphQL gateway", url: url("acme/api/pull/12"),
                repository: "acme/api", author: "frank", additions: 2400, deletions: 310, ci: .failure, hasConflicts: true,
                kind: .team(["Backend"]), requestedAt: ago(24 * 45)),
            ReviewRequest(
                id: "4", number: 77, title: "WIP: new onboarding flow", url: url("acme/mobile/pull/77"),
                repository: "acme/mobile", author: "carol", isDraft: true, additions: 900, deletions: 15,
                kind: .team(["Mobile", "Design"]), requestedAt: ago(0.3)),
        ]
    }

    /// PRs you reviewed: one with fixes pushed since, two waiting on the author.
    static var reviewed: [ReviewRequest] {
        func ago(_ hours: Double) -> Date { .now.addingTimeInterval(-hours * 3600) }
        func url(_ path: String) -> URL { URL(string: "https://github.com/\(path)")! }

        return [
            ReviewRequest(
                id: "6", number: 455, title: "Rate limit the public API", url: url("acme/api/pull/455"),
                repository: "acme/api", author: "erin", additions: 180, deletions: 22, ci: .success,
                decision: .changesRequested,
                kind: .reviewed(.init(verdict: .changesRequested, submittedAt: ago(28), newCommits: 3)),
                requestedAt: nil, headSHA: "d4"),
            ReviewRequest(
                id: "7", number: 88, title: "Add dark mode to settings", url: url("acme/web/pull/88"),
                repository: "acme/web", author: "bob", additions: 64, deletions: 10, ci: .failure,
                decision: .changesRequested,
                kind: .reviewed(.init(verdict: .changesRequested, submittedAt: ago(50), newCommits: 0)),
                requestedAt: nil, headSHA: "e5"),
            ReviewRequest(
                id: "8", number: 471, title: "Log slow queries", url: url("acme/api/pull/471"),
                repository: "acme/api", author: "alice", additions: 40, deletions: 2, ci: .success,
                decision: .approved,
                kind: .reviewed(.init(verdict: .approved, submittedAt: ago(20), newCommits: 0)),
                requestedAt: nil, headSHA: "f6"),
        ]
    }

    /// Reviews in each band (one of an older commit), three that agree, three that don't,
    /// and three still running.
    static var reviewRuns: [String: ReviewRun] {
        func run(_ head: String, _ number: Int, _ scores: [Int?]) -> ReviewRun {
            ReviewRun(headless: true, headSHA: head, number: number, startedAt: .now, preparing: false, threads: scores.map {
                ReviewRun.Thread(phase: $0 == nil ? .running : .done, worktree: "", score: $0)
            })
        }
        return [
            "1": run("a1", 482, [82, 86, 79]),
            "2": run("b2", 91, [88, nil, nil]),
            "3": run("old", 1204, [94]),
            "7": run("e5", 88, [45, 78, 80]),
            "4": ReviewRun(headSHA: "c3", number: 77, startedAt: .now, preparing: false,
                           threads: [ReviewRun.Thread(phase: .stopped, worktree: "")]),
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
