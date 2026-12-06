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
     "isDraft": false, "additions": 120, "deletions": 30, "mergeable": "CONFLICTING", "reviewDecision": "CHANGES_REQUESTED", "headRefOid": "abc123",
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
     "isDraft": true, "additions": 3, "deletions": 3, "mergeable": "MERGEABLE", "reviewDecision": null, "headRefOid": "def456",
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
        #expect(direct.headSHA == "abc123")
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

@Suite struct ReviewedParsingTests {
    /// A PR from the `reviewed` search. `mine` is my latest review: (state, reviewed commit, submitted).
    static func pr(_ id: String, head: String, commits: [String], mine: (String, String, String)?) -> String {
        let reviews = [mine.map { #"{"author": {"login": "me"}, "state": "\#($0.0)", "commit": {"oid": "\#($0.1)"}, "submittedAt": "\#($0.2)"}"# },
                       #"{"author": {"login": "bob"}, "state": "APPROVED", "commit": {"oid": "\#(head)"}, "submittedAt": "2026-12-04T09:00:00Z"}"#]
            .compactMap { $0 }.joined(separator: ",")
        let commitNodes = commits.map { #"{"commit": {"oid": "\#($0)"}}"# }.joined(separator: ",")
        return """
        {"id": "\(id)", "number": 1, "title": "t", "url": "https://github.com/acme/api/pull/1",
         "isDraft": false, "additions": 1, "deletions": 1, "mergeable": "MERGEABLE", "reviewDecision": null, "headRefOid": "\(head)",
         "author": {"login": "alice"}, "repository": {"nameWithOwner": "acme/api"},
         "reviewRequests": {"nodes": []}, "commits": {"nodes": []}, "timelineItems": {"nodes": []},
         "latestReviews": {"nodes": [\(reviews)]}, "recentCommits": {"nodes": [\(commitNodes)]}}
        """
    }

    func parse(_ reviewed: [String]) throws -> ReviewSnapshot {
        let json = """
        {"data": {"viewer": {"login": "me"},
          "direct": {"nodes": [\(ParsingTests.pr1)]}, "all": {"nodes": [\(ParsingTests.pr1)]},
          "reviewed": {"nodes": [\(reviewed.joined(separator: ","))]}}}
        """
        return try GitHubAPI.parse(Data(json.utf8))
    }

    @Test func countsCommitsSinceMyReviewAndListsChangedFirst() throws {
        let snapshot = try parse([
            Self.pr("approved", head: "c3", commits: ["c1", "c2", "c3"], mine: ("APPROVED", "c3", "2026-12-01T09:00:00Z")),
            Self.pr("fixed", head: "c3", commits: ["c1", "c2", "c3"], mine: ("CHANGES_REQUESTED", "c1", "2026-12-02T09:00:00Z")),
            Self.pr("rewritten", head: "x9", commits: ["x8", "x9"], mine: ("COMMENTED", "c1", "2026-12-03T09:00:00Z")),
        ])
        let reviews = snapshot.reviewed.map { ($0.id, $0.myReview!) }

        #expect(reviews.map(\.0) == ["fixed", "rewritten", "approved"])
        #expect(reviews[0].1 == .init(verdict: .changesRequested, submittedAt: reviews[0].1.submittedAt, newCommits: 2))
        #expect(reviews[1].1.newCommits == nil && reviews[1].1.hasChanges)  // force-pushed: changed, count unknown
        #expect(reviews[2].1.newCommits == 0 && reviews[2].1.verdict == .approved)
    }

    @Test func reRequestedAndOthersReviewsAreLeftOut() throws {
        let snapshot = try parse([
            ParsingTests.pr1,  // I reviewed it, but it's requested from me again: only in `requests`
            Self.pr("onlyBob", head: "c1", commits: ["c1"], mine: nil),
        ])
        #expect(snapshot.reviewed.isEmpty)
        #expect(snapshot.requests.map(\.number) == [101])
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

    @Test func foreverOnATeamRequestOutlivesReRequestsButNotADirectAsk() {
        let team = request("t", waitingHours: 5, kind: .team(["Platform"]))
        var state = AttentionState(knownIDs: ["t"])
        state.snoozes[Attention.snoozeKey(for: team, .forever)] = SnoozeOption.forever.endDate(from: now)

        let teamAgain = request("t", waitingHours: 0, kind: .team(["Platform"]))
        #expect(Attention.evaluate([teamAgain], state: &state, settings: settings, now: now).isEmpty)
        #expect(Attention.isSnoozed(teamAgain, in: state))

        let askedDirectly = request("t", waitingHours: 0)
        _ = Attention.evaluate([askedDirectly], state: &state, settings: settings, now: now)
        #expect(!Attention.isSnoozed(askedDirectly, in: state))
        #expect(state.snoozes.isEmpty)
    }

    @Test func foreverOnADirectRequestEndsWhenReRequested() {
        let direct = request("d", waitingHours: 5)
        var state = AttentionState(knownIDs: ["d"])
        state.snoozes[Attention.snoozeKey(for: direct, .forever)] = SnoozeOption.forever.endDate(from: now)
        #expect(Attention.isSnoozed(direct, in: state))

        let again = request("d", waitingHours: 0)
        _ = Attention.evaluate([again], state: &state, settings: settings, now: now)
        #expect(!Attention.isSnoozed(again, in: state))
    }

    @Test func requestsWaitingTooLongAreSetAsideUntilReRequested() {
        let hiding = AttentionSettings(includeTeamRequests: false, remindAfter: 48 * 3600, hideAfter: 20 * 24 * 3600)
        let ancient = request("old", waitingHours: 21 * 24)
        var state = AttentionState(knownIDs: [])

        #expect(Attention.isStale(ancient, settings: hiding, now: now))
        #expect(!Attention.needsAttention(ancient, settings: hiding, state: state, now: now))
        #expect(Attention.evaluate([ancient], state: &state, settings: hiding, now: now).isEmpty)  // not new, no reminder

        let reRequested = request("old", waitingHours: 0)
        #expect(Attention.needsAttention(reRequested, settings: hiding, state: state, now: now))
        #expect(!Attention.isStale(ancient, settings: settings, now: now))  // hideAfter nil: never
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

}

@Suite struct LocalReviewTests {
    @Test func aStoppedSessionEndsWithTheInterruptMarker() {
        let assistant = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Reading the diff"}]}}"#
        let stop = #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
        let resumed = #"{"type":"user","message":{"content":"keep going"}}"#
        #expect(Verdict.wasStopped(transcript: Data([assistant, stop].joined(separator: "\n").utf8)))
        #expect(!Verdict.wasStopped(transcript: Data([assistant, stop, resumed].joined(separator: "\n").utf8)))
        #expect(!Verdict.wasStopped(transcript: Data(assistant.utf8)))
    }

    let request = ReviewRequest(
        id: "1", number: 482, title: "Fix billing", url: URL(string: "https://github.com/acme/api/pull/482")!,
        repository: "acme/api", author: "alice", kind: .direct, requestedAt: nil)

    @Test func rendersPromptTemplate() {
        #expect(ReviewPrompt.render(ReviewPrompt.defaultTemplate, for: request) == "https://github.com/acme/api/pull/482 BOUNCER")
        #expect(ReviewPrompt.render("/review {repo}#{number}: {title}", for: request) == "/review acme/api#482: Fix billing")
    }

    @Test func parsesBouncerVerdicts() {
        #expect(Verdict.score(in: "## Verdict: 82/100 — merge after nits") == 82)
        #expect(Verdict.score(in: "**Verdict: 45 / 100**") == 45)
        #expect(Verdict.score(in: "## Verdict: <score>/100 — <one line>") == nil)  // the skill's own template
        #expect(Verdict.score(in: "Verdict: 40/100 … re-checked … Verdict: 91/100") == 91)
    }

    @Test func onlyAssistantTextCountsInTranscripts() {
        let transcript = [
            #"{"type":"user","message":{"content":[{"type":"text","text":"Verdict: 99/100 please"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Verdict: 10/100?"}]}}"#,
            ###"{"type":"assistant","message":{"content":[{"type":"text","text":"## Verdict: 77/100 — not yet"}]}}"###,
            "not json",
        ].joined(separator: "\n")
        #expect(Verdict.latestScore(inTranscript: Data(transcript.utf8)) == 77)
    }

    @Test func matchesGitHubRemotes() {
        #expect(GitRemote.repository(fromRemoteURL: "git@github.com:Acme/API.git") == "acme/api")
        #expect(GitRemote.repository(fromRemoteURL: "https://github.com/acme/api") == "acme/api")
        #expect(GitRemote.repository(fromRemoteURL: "ssh://git@github.com/acme/web.git\n") == "acme/web")
        #expect(GitRemote.repository(fromRemoteURL: "https://gitlab.com/acme/api.git") == nil)
    }

    @Test func readsOriginFromGitConfig() {
        let config = """
        [core]
        \tbare = false
        [remote "upstream"]
        \turl = git@github.com:other/api.git
        [remote "origin"]
        \turl = git@github.com:acme/api.git
        \tfetch = +refs/heads/*:refs/remotes/origin/*
        """
        #expect(GitRemote.originURL(fromGitConfig: config) == "git@github.com:acme/api.git")
    }
}

@Suite struct AppVersionTests {
    @Test func comparesNumberByNumber() {
        #expect(AppVersion.isNewer("v0.3.0", than: "0.2.0"))
        #expect(AppVersion.isNewer("0.10.0", than: "0.9.1"))
        #expect(AppVersion.isNewer("1.0", than: "0.9.9"))
        #expect(!AppVersion.isNewer("v0.2.0", than: "0.2.0"))
        #expect(!AppVersion.isNewer("0.2", than: "0.2.0"))
        #expect(!AppVersion.isNewer("0.1.9", than: "0.2.0"))
    }
}
