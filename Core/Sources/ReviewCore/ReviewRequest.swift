import Foundation

/// An open pull request in your queue: waiting for a review from you or one of your teams,
/// or one you've already reviewed that isn't merged yet.
public struct ReviewRequest: Identifiable, Equatable, Sendable {
    /// Why it's in your list.
    public enum Kind: Equatable, Sendable {
        case direct
        /// Names of the requested teams. We don't know which of them you're on
        /// without the `read:org` scope, so this lists every requested team.
        case team([String])
        /// You reviewed it and nobody has asked you again. Never counts or notifies.
        case reviewed(MyReview)
    }

    /// Your latest review of a PR and what happened since.
    public struct MyReview: Equatable, Sendable {
        public enum Verdict: Sendable { case approved, changesRequested, commented, dismissed }

        public let verdict: Verdict
        public let submittedAt: Date?
        /// Commits pushed after the one you reviewed. Nil when that commit is no longer in the
        /// PR's recent history (force-pushed away, or many commits since): changed, count unknown.
        public let newCommits: Int?

        public init(verdict: Verdict, submittedAt: Date?, newCommits: Int?) {
            self.verdict = verdict
            self.submittedAt = submittedAt
            self.newCommits = newCommits
        }

        public var hasChanges: Bool { newCommits != 0 }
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
    /// The PR's latest commit. A local review of an older commit is outdated.
    public let headSHA: String
    /// When the latest review request for you (or your team) was made.
    /// Nil only if it's missing from the PR's recent timeline.
    public let requestedAt: Date?

    public init(
        id: String, number: Int, title: String, url: URL, repository: String, author: String,
        isDraft: Bool = false, additions: Int = 0, deletions: Int = 0, ci: CIStatus = .none,
        hasConflicts: Bool = false, decision: Decision = .none, kind: Kind, requestedAt: Date?,
        headSHA: String = ""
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
        self.headSHA = headSHA
    }

    public var isDirect: Bool { kind == .direct }

    public var myReview: MyReview? {
        if case .reviewed(let review) = kind { review } else { nil }
    }
}
