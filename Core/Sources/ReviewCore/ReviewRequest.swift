import Foundation

/// An open pull request that is waiting for a review from you or one of your teams.
public struct ReviewRequest: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case direct
        /// Names of the requested teams. We don't know which of them you're on
        /// without the `read:org` scope, so this lists every requested team.
        case team([String])
    }

    public enum CIStatus: Sendable { case success, failure, pending, none }
    public enum Decision: Sendable { case approved, changesRequested, none }

    public let id: String
    public let number: Int
    public let title: String
    public let url: URL
    public let repository: String
    public let author: String
    public let isDraft: Bool
    public let additions: Int
    public let deletions: Int
    public let ci: CIStatus
    public let hasConflicts: Bool
    public let decision: Decision
    public let kind: Kind
    /// When the latest review request for you (or your team) was made.
    /// Nil only if it's missing from the PR's recent timeline.
    public let requestedAt: Date?

    public init(
        id: String, number: Int, title: String, url: URL, repository: String, author: String,
        isDraft: Bool = false, additions: Int = 0, deletions: Int = 0, ci: CIStatus = .none,
        hasConflicts: Bool = false, decision: Decision = .none, kind: Kind, requestedAt: Date?
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.author = author
        self.isDraft = isDraft
        self.additions = additions
        self.deletions = deletions
        self.ci = ci
        self.hasConflicts = hasConflicts
        self.decision = decision
        self.kind = kind
        self.requestedAt = requestedAt
    }

    public var isDirect: Bool { kind == .direct }
}
