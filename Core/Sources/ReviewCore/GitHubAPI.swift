import Foundation

public enum GitHubError: LocalizedError, Equatable {
    case unauthorized
    case http(Int)
    case graphQL(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "GitHub rejected the token. Check it in Settings."
        case .http(let code): "GitHub returned HTTP \(code)."
        case .graphQL(let message): message
        }
    }
}

/// One fetch: who you are, what's waiting for you, and what you've reviewed that's still open.
public struct ReviewSnapshot: Sendable {
    public let login: String
    public let requests: [ReviewRequest]
    /// Kept apart from `requests` so they never reach the badge or notifications.
    public let reviewed: [ReviewRequest]
}

public struct GitHubClient: Sendable {
    private let token: String
    private let session: URLSession

    public init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    public func fetchReviewRequests() async throws -> ReviewSnapshot {
        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        request.httpMethod = "POST"
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": GitHubAPI.query,
            "variables": GitHubAPI.variables,
        ])

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw http.statusCode == 401 ? GitHubError.unauthorized : GitHubError.http(http.statusCode)
        }
        return try GitHubAPI.parse(data)
    }
}

public enum GitHubAPI {
    /// `user-review-requested` matches only direct requests; `review-requested`
    /// also includes requests to your teams. Team requests = all − direct.
    static let variables = [
        "direct": "is:open is:pr archived:false user-review-requested:@me",
        "all": "is:open is:pr archived:false review-requested:@me",
        "reviewed": "is:open is:pr archived:false reviewed-by:@me -author:@me",
    ]

    static let query = """
    query($direct: String!, $all: String!, $reviewed: String!) {
      viewer { login }
      direct: search(query: $direct, type: ISSUE, first: 50) { nodes { ...PR } }
      all: search(query: $all, type: ISSUE, first: 50) { nodes { ...PR } }
      reviewed: search(query: $reviewed, type: ISSUE, first: 50) { nodes { ...PR ...Reviewed } }
    }
    fragment PR on PullRequest {
      id number title url isDraft additions deletions mergeable reviewDecision headRefOid
      author { login }
      repository { nameWithOwner }
      reviewRequests(first: 20) {
        nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug name } } }
      }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
      timelineItems(itemTypes: [REVIEW_REQUESTED_EVENT], last: 30) {
        nodes { ... on ReviewRequestedEvent { createdAt requestedReviewer { __typename ... on User { login } ... on Team { slug } } } }
      }
    }
    fragment Reviewed on PullRequest {
      latestReviews(first: 50) { nodes { author { login } state submittedAt commit { oid } } }
      recentCommits: commits(last: 50) { nodes { commit { oid } } }
    }
    """

    /// Decodes a GraphQL response; requests come oldest first.
    public static func parse(_ data: Data) throws -> ReviewSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let response = try decoder.decode(Response.self, from: data)
        if let error = response.errors?.first { throw GitHubError.graphQL(error.message) }
        guard let payload = response.data else { throw GitHubError.graphQL("Empty response from GitHub.") }
        let requests = requests(from: payload)
        return ReviewSnapshot(login: payload.viewer.login, requests: requests,
                              reviewed: reviewed(from: payload, excluding: Set(requests.map(\.id))))
    }

    /// PRs you reviewed that aren't waiting on you again (a re-request puts them back in
    /// `requests`). Ones with new commits since your review come first, then oldest review first.
    static func reviewed(from payload: Payload, excluding requested: Set<String>) -> [ReviewRequest] {
        let login = payload.viewer.login
        return (payload.reviewed?.prs ?? []).compactMap { pr -> ReviewRequest? in
            guard !requested.contains(pr.id),
                  let mine = pr.latestReviews?.items.first(where: { $0.author?.login == login }) else { return nil }

            // The PR's commits, oldest first; the ones after the reviewed commit are new.
            let commits = pr.recentCommits?.items.map(\.commit.oid) ?? []
            let newCommits: Int? = if mine.commit?.oid == pr.headRefOid {
                0
            } else if let reviewed = mine.commit?.oid, let index = commits.lastIndex(of: reviewed) {
                commits.count - 1 - index
            } else {
                nil
            }
            let review = ReviewRequest.MyReview(
                verdict: verdict(mine.state), submittedAt: mine.submittedAt, newCommits: newCommits)
            return makeRequest(pr, kind: .reviewed(review), requestedAt: nil)
        }
        .sorted { a, b in
            let (ra, rb) = (a.myReview!, b.myReview!)
            if ra.hasChanges != rb.hasChanges { return ra.hasChanges }
            return (ra.submittedAt ?? .distantPast) < (rb.submittedAt ?? .distantPast)
        }
    }

    private static func verdict(_ state: String) -> ReviewRequest.MyReview.Verdict {
        switch state {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "DISMISSED": .dismissed
        default: .commented
        }
    }

    static func requests(from payload: Payload) -> [ReviewRequest] {
        let login = payload.viewer.login
        let directIDs = Set(payload.direct.prs.map(\.id))

        // `all` should be a superset of `direct`, but the two searches can disagree
        // for a moment while GitHub's index updates, so merge both.
        var seen = Set<String>()
        let prs = (payload.direct.prs + payload.all.prs).filter { seen.insert($0.id).inserted }

        return prs.map { pr in
            let requestedTeams = pr.reviewRequests.items.compactMap { $0.requestedReviewer }
                .filter { $0.typename == "Team" }
            let isDirect = directIDs.contains(pr.id)

            // The request that matters is the latest one aimed at you (or, for team
            // requests, at one of the currently requested teams). A re-request resets it.
            let teamSlugs = Set(requestedTeams.compactMap(\.slug))
            let requestedAt = pr.timelineItems.items
                .filter { event in
                    guard let reviewer = event.requestedReviewer else { return false }
                    return isDirect
                        ? reviewer.login == login
                        : reviewer.slug.map(teamSlugs.contains) ?? false
                }
                .compactMap(\.createdAt)
                .max()

            return makeRequest(pr, kind: isDirect ? .direct : .team(requestedTeams.compactMap(\.name)),
                               requestedAt: requestedAt)
        }
        .sorted { ($0.requestedAt ?? .distantFuture) < ($1.requestedAt ?? .distantFuture) }
    }

    private static func makeRequest(_ pr: PullRequest, kind: ReviewRequest.Kind, requestedAt: Date?) -> ReviewRequest {
        ReviewRequest(
            id: pr.id,
            number: pr.number,
            title: pr.title,
            url: pr.url,
            repository: pr.repository.nameWithOwner,
            author: pr.author?.login ?? "ghost",
            isDraft: pr.isDraft,
            additions: pr.additions,
            deletions: pr.deletions,
            ci: ciStatus(pr.commits.items.first?.commit.statusCheckRollup?.state),
            hasConflicts: pr.mergeable == "CONFLICTING",
            decision: decision(pr.reviewDecision),
            kind: kind,
            requestedAt: requestedAt,
            headSHA: pr.headRefOid
        )
    }

    private static func decision(_ value: String?) -> ReviewRequest.Decision {
        switch value {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        default: .none
        }
    }

    private static func ciStatus(_ state: String?) -> ReviewRequest.CIStatus {
        switch state {
        case "SUCCESS": .success
        case "FAILURE", "ERROR": .failure
        case "PENDING", "EXPECTED": .pending
        default: .none
        }
    }
}

// MARK: - Response shape (mirrors the query above)

extension GitHubAPI {
    struct Response: Decodable {
        let data: Payload?
        let errors: [GraphQLError]?
    }

    struct GraphQLError: Decodable { let message: String }

    struct Payload: Decodable {
        let viewer: Viewer
        let direct: Search
        let all: Search
        let reviewed: Search?
    }

    struct Viewer: Decodable { let login: String }

    struct Search: Decodable {
        let nodes: [PullRequest?]
        var prs: [PullRequest] { nodes.compactMap { $0 } }
    }

    struct Connection<Node: Decodable>: Decodable {
        let nodes: [Node?]?
        var items: [Node] { nodes?.compactMap { $0 } ?? [] }
    }

    struct PullRequest: Decodable {
        let id: String
        let number: Int
        let title: String
        let url: URL
        let isDraft: Bool
        let additions: Int
        let deletions: Int
        let mergeable: String
        let reviewDecision: String?
        let headRefOid: String
        let author: Author?  // null when the author's account was deleted
        let repository: Repository
        let reviewRequests: Connection<RequestNode>
        let commits: Connection<CommitNode>
        let timelineItems: Connection<RequestedEvent>
        // Only in the `reviewed` search (the Reviewed fragment).
        let latestReviews: Connection<ReviewNode>?
        let recentCommits: Connection<CommitRef>?
    }

    struct ReviewNode: Decodable {
        struct Commit: Decodable { let oid: String }
        let author: Author?
        let state: String
        let submittedAt: Date?
        let commit: Commit?
    }

    struct CommitRef: Decodable {
        struct Commit: Decodable { let oid: String }
        let commit: Commit
    }

    struct Author: Decodable { let login: String }
    struct Repository: Decodable { let nameWithOwner: String }
    struct RequestNode: Decodable { let requestedReviewer: Reviewer? }

    struct Reviewer: Decodable {
        let typename: String
        let login: String?
        let slug: String?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case typename = "__typename", login, slug, name
        }
    }

    struct CommitNode: Decodable {
        struct Commit: Decodable { let statusCheckRollup: Rollup? }
        struct Rollup: Decodable { let state: String }
        let commit: Commit
    }

    struct RequestedEvent: Decodable {
        let createdAt: Date?
        let requestedReviewer: Reviewer?
    }
}
