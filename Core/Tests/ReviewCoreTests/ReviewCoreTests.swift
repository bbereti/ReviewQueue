import Foundation
import Testing
@testable import ReviewCore

@Suite struct ParsingTests {
    /// PR 1: requested from me directly, then re-requested after new commits.
    /// PR 2: requested from my team only (appears in `all`, not in `direct`).
    static let fixture = """
    {"data": {
      "viewer": {"login": "me"},
      "direct": {"nodes": [\(pr1)]},
      "all": {"nodes": [\(pr1), \(pr2)]}
    }}
    """

    static let pr1 = """
    {"id": "PR_1", "number": 101, "title": "Add billing", "url": "https://github.com/acme/api/pull/101",
     "isDraft": false, "additions": 120, "deletions": 30, "mergeable": "CONFLICTING", "reviewDecision": "CHANGES_REQUESTED",
     "author": {"login": "alice"}, "repository": {"nameWithOwner": "acme/api"},
     "reviewRequests": {"nodes": [{"requestedReviewer": {"__typename": "User", "login": "me"}}]},
     "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "FAILURE"}}}]},
     "timelineItems": {"nodes": [
       {"createdAt": "2026-12-01T09:00:00Z", "requestedReviewer": {"__typename": "User", "login": "me"}},
       {"createdAt": "2026-12-02T09:00:00Z", "requestedReviewer": {"__typename": "User", "login": "bob"}},
       {"createdAt": "2026-12-03T09:00:00Z", "requestedReviewer": {"__typename": "User", "login": "me"}}
     ]}}
    """

    static let pr2 = """
    {"id": "PR_2", "number": 7, "title": "Bump deps", "url": "https://github.com/acme/web/pull/7",
     "isDraft": true, "additions": 3, "deletions": 3, "mergeable": "MERGEABLE", "reviewDecision": null,
     "author": null, "repository": {"nameWithOwner": "acme/web"},
     "reviewRequests": {"nodes": [{"requestedReviewer": {"__typename": "Team", "slug": "platform", "name": "Platform"}}]},
     "commits": {"nodes": [{"commit": {"statusCheckRollup": null}}]},
     "timelineItems": {"nodes": [
       {"createdAt": "2026-11-30T12:00:00Z", "requestedReviewer": {"__typename": "Team", "slug": "platform"}}
     ]}}
    """

    @Test func splitsDirectAndTeamRequestsOldestFirst() throws {
        let requests = try GitHubAPI.parse(Data(Self.fixture.utf8)).requests

        #expect(requests.map(\.number) == [7, 101])  // team PR was requested earlier
        #expect(requests[0].kind == .team(["Platform"]))
        #expect(requests[1].kind == .direct)
    }

    @Test func waitingTimeUsesLatestRequestForMe() throws {
        let direct = try #require(try GitHubAPI.parse(Data(Self.fixture.utf8)).requests.first { $0.number == 101 })
        // The re-request on Dec 3 counts, not the first request or bob's request.
        #expect(direct.requestedAt == ISO8601DateFormatter().date(from: "2026-12-03T09:00:00Z"))
    }

    @Test func mapsStatusFields() throws {
        let requests = try GitHubAPI.parse(Data(Self.fixture.utf8)).requests
        let direct = try #require(requests.first { $0.number == 101 })
        let team = try #require(requests.first { $0.number == 7 })

        #expect(direct.ci == .failure && direct.hasConflicts && direct.decision == .changesRequested)
        #expect(team.ci == .none && team.isDraft && team.author == "ghost")
    }

    @Test func returnsViewerLogin() throws {
        #expect(try GitHubAPI.parse(Data(Self.fixture.utf8)).login == "me")
    }

    @Test func surfacesGraphQLErrors() {
        let body = #"{"data": null, "errors": [{"message": "Bad credentials"}]}"#
        #expect(throws: GitHubError.graphQL("Bad credentials")) { try GitHubAPI.parse(Data(body.utf8)) }
    }
}

@Suite struct AttentionTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let settings = AttentionSettings(includeTeamRequests: false, remindAfter: 48 * 3600)

    func request(_ id: String, waitingHours: Double, kind: ReviewRequest.Kind = .direct) -> ReviewRequest {
        ReviewRequest(
            id: id, number: 1, title: "t", url: URL(string: "https://github.com")!, repository: "r", author: "a",
            kind: kind, requestedAt: now.addingTimeInterval(-waitingHours * 3600))
    }

    @Test func firstFetchNeverCountsAsNew() {
        var state = AttentionState()
        let fresh = request("a", waitingHours: 1)
        #expect(Attention.evaluate([fresh], state: &state, settings: settings, now: now).isEmpty)

        let newer = request("b", waitingHours: 0)
        #expect(Attention.evaluate([fresh, newer], state: &state, settings: settings, now: now) == [.newRequest(newer)])
    }

    @Test func remindsOnceAfterThreshold() {
        let old = request("old", waitingHours: 50)
        var state = AttentionState(knownIDs: ["old"])

        #expect(Attention.evaluate([old], state: &state, settings: settings, now: now) == [.reminder(old)])
        #expect(Attention.evaluate([old], state: &state, settings: settings, now: now).isEmpty)
    }

    @Test func snoozedRequestsDontCountOrRemind() {
        let old = request("old", waitingHours: 50)
        var state = AttentionState(knownIDs: ["old"], snoozes: [Attention.key(for: old): now.addingTimeInterval(3600)])

        #expect(!Attention.needsAttention(old, settings: settings, state: state))
        #expect(Attention.evaluate([old], state: &state, settings: settings, now: now).isEmpty)
    }

    @Test func endedSnoozeNudgesOnceAndReplacesTheDueReminder() {
        let old = request("old", waitingHours: 50)
        var state = AttentionState(knownIDs: ["old"], snoozes: [Attention.key(for: old): now])

        #expect(Attention.evaluate([old], state: &state, settings: settings, now: now) == [.snoozeEnded(old)])
        #expect(Attention.needsAttention(old, settings: settings, state: state))
        #expect(Attention.evaluate([old], state: &state, settings: settings, now: now).isEmpty)
    }

    @Test func reRequestEndsTheSnooze() {
        let first = request("a", waitingHours: 30)
        var state = AttentionState(knownIDs: ["a"], snoozes: [Attention.key(for: first): now.addingTimeInterval(3600)])

        let reRequested = request("a", waitingHours: 0)  // same PR, new request time
        _ = Attention.evaluate([reRequested], state: &state, settings: settings, now: now)
        #expect(state.snoozes.isEmpty)
        #expect(Attention.needsAttention(reRequested, settings: settings, state: state))
    }

    @Test func teamRequestsOnlyCountWhenEnabled() {
        let team = request("t", waitingHours: 1, kind: .team(["Platform"]))
        #expect(!Attention.needsAttention(team, settings: settings, state: AttentionState()))
        let withTeams = AttentionSettings(includeTeamRequests: true, remindAfter: nil)
        #expect(Attention.needsAttention(team, settings: withTeams, state: AttentionState()))
    }

    @Test func waitingLabels() {
        #expect(Attention.waitingLabel(since: now.addingTimeInterval(-30), now: now) == "now")
        #expect(Attention.waitingLabel(since: now.addingTimeInterval(-5 * 3600), now: now) == "5h")
        #expect(Attention.waitingLabel(since: now.addingTimeInterval(-50 * 3600), now: now) == "2d")
    }
}

@Suite struct SnoozeOptionTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Budapest")!
        return calendar
    }

    func date(_ string: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        return formatter.date(from: string)!
    }

    @Test func tomorrowIsNextMorningEvenLateAtNight() {
        #expect(SnoozeOption.tomorrow.endDate(from: date("2026-12-02T23:30:00"), calendar: calendar) == date("2026-12-03T09:00:00"))
    }

    @Test func mondayIsNeverToday() {
        // 2026-12-07 is a Monday.
        #expect(SnoozeOption.monday.endDate(from: date("2026-12-07T08:00:00"), calendar: calendar) == date("2026-12-14T09:00:00"))
        #expect(SnoozeOption.monday.endDate(from: date("2026-12-04T15:00:00"), calendar: calendar) == date("2026-12-07T09:00:00"))
    }
}
