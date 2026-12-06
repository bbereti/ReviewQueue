import Foundation
import Observation
import ReviewCore
import UserNotifications

@MainActor @Observable
final class ReviewStore {
    private(set) var requests: [ReviewRequest] = []
    /// Open PRs you've reviewed and aren't asked to again. Shown, but never counted or notified.
    private(set) var reviewed: [ReviewRequest] = []
    /// The GitHub account of the last successful fetch.
    private(set) var login: String?
    private(set) var lastUpdated: Date?
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    private(set) var tokenSource: TokenProvider.Source = .missing
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    /// A newer release, when there is one (Updater.swift).
    var update: Updater.Release?
    var isUpdating = false
    var lastUpdateCheck: Date?
    private(set) var attention: AttentionState {
        didSet { persistAttention() }
    }

    /// Whether team requests count in the badge and notify.
    /// Off by default: with CODEOWNERS, team requests are often too noisy to be a to-do.
    var includeTeamRequests: Bool {
        didSet { defaults.set(includeTeamRequests, forKey: "includeTeamRequests") }
    }
    /// Requests waiting longer than this many days move to a folded section and stop counting.
    /// 0 never hides. 20 by default: some requests are so old that nobody will ever review them.
    var hideAfterDays: Int {
        didSet { defaults.set(hideAfterDays, forKey: "hideAfterDays") }
    }
    /// 0 turns reminders off.
    var reminderHours: Int {
        didSet { defaults.set(reminderHours, forKey: "reminderHours") }
    }
    var notifyNewRequests: Bool {
        didSet { defaults.set(notifyNewRequests, forKey: "notifyNewRequests") }
    }
    var notifySnoozeEnded: Bool {
        didSet { defaults.set(notifySnoozeEnded, forKey: "notifySnoozeEnded") }
    }

    // MARK: Local reviews (ReviewRun.swift)

    /// Keyed by PR id.
    var reviewRuns: [String: ReviewRun] {
        didSet { if !isDemo { defaults.set(try? JSONEncoder().encode(reviewRuns), forKey: "reviewRuns") } }
    }
    var reviewRunner: ReviewRunner {
        didSet { defaults.set(reviewRunner.rawValue, forKey: "reviewRunner") }
    }
    /// The first message of a review session; see `ReviewPrompt.render` for the placeholders.
    var reviewTemplate: String {
        didSet { defaults.set(reviewTemplate, forKey: "reviewTemplate") }
    }
    /// Folders to look for your checkouts in, two levels deep.
    var reviewRoots: [String] {
        didSet { defaults.set(reviewRoots, forKey: "reviewRoots") }
    }
    /// Full review threads to start per PR; ⌃-click on Clawd picks another number once.
    var reviewsPerPR: Int {
        didSet { defaults.set(reviewsPerPR, forKey: "reviewsPerPR") }
    }
    var notifyReviewFinished: Bool {
        didSet { defaults.set(notifyReviewFinished, forKey: "notifyReviewFinished") }
    }

    var settings: AttentionSettings {
        AttentionSettings(
            includeTeamRequests: includeTeamRequests,
            remindAfter: reminderHours > 0 ? TimeInterval(reminderHours * 3600) : nil,
            hideAfter: hideAfterDays > 0 ? TimeInterval(hideAfterDays * 24 * 3600) : nil)
    }

    var direct: [ReviewRequest] { active.filter(\.isDirect) }
    var team: [ReviewRequest] { active.filter { !$0.isDirect } }
    var snoozed: [ReviewRequest] { requests.filter { Attention.isSnoozed($0, in: attention) } }
    /// Waiting longer than `hideAfterDays`, and not snoozed.
    var stale: [ReviewRequest] {
        let settings = settings
        return requests.filter { !Attention.isSnoozed($0, in: attention) && Attention.isStale($0, settings: settings, now: .now) }
    }
    var badgeCount: Int {
        requests.filter { Attention.needsAttention($0, settings: settings, state: attention) }.count
    }
    private var active: [ReviewRequest] {
        let settings = settings
        return requests.filter {
            !Attention.isSnoozed($0, in: attention) && !Attention.isStale($0, settings: settings, now: .now)
        }
    }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored let isDemo: Bool
    @ObservationIgnored private(set) var notifier: Notifier?
    @ObservationIgnored var isTrackingReviews = false
    @ObservationIgnored private var refreshAgain = false
    private let pollInterval: Duration = .seconds(90)

    init(demo: Bool = false) {
        isDemo = demo
        includeTeamRequests = defaults.bool(forKey: "includeTeamRequests")
        reminderHours = defaults.object(forKey: "reminderHours") as? Int ?? 48
        hideAfterDays = defaults.object(forKey: "hideAfterDays") as? Int ?? 20
        notifyNewRequests = defaults.object(forKey: "notifyNewRequests") as? Bool ?? true
        notifySnoozeEnded = defaults.object(forKey: "notifySnoozeEnded") as? Bool ?? true
        attention = AttentionState(
            remindedKeys: Set(defaults.stringArray(forKey: "remindedKeys") ?? []),
            snoozes: defaults.dictionary(forKey: "snoozes") as? [String: Date] ?? [:])
        var runs = defaults.data(forKey: "reviewRuns").flatMap { try? JSONDecoder().decode([String: ReviewRun].self, from: $0) } ?? [:]
        for (id, run) in runs where run.phase == .preparing {  // the app quit mid-checkout
            runs[id]?.preparing = false
            runs[id]?.error = "Interrupted."
        }
        reviewRuns = runs
        reviewRunner = defaults.string(forKey: "reviewRunner").flatMap(ReviewRunner.init(rawValue:))
            ?? (demo ? .app : .suggested)
        reviewTemplate = defaults.string(forKey: "reviewTemplate") ?? ReviewPrompt.defaultTemplate
        reviewRoots = defaults.stringArray(forKey: "reviewRoots") ?? ["~/Code"]
        notifyReviewFinished = defaults.object(forKey: "notifyReviewFinished") as? Bool ?? true
        reviewsPerPR = defaults.object(forKey: "reviewsPerPR") as? Int ?? 1

        if demo {
            requests = DemoData.requests
            reviewed = DemoData.reviewed
            attention = DemoData.attention(for: requests)
            reviewRuns = DemoData.reviewRuns
            login = "you"
            lastUpdated = .now
            tokenSource = .githubCLI
        } else {
            notifier = Notifier { [weak self] key, option in self?.snooze(key: key, option) }
            Task { await pollForever() }
            Task { await trackReviews() }  // reviews still running when the app quit
        }
    }

    // MARK: Snoozing

    func snoozeEnd(for request: ReviewRequest) -> Date? {
        Attention.snoozeEnd(for: request, in: attention)
    }

    func snooze(_ request: ReviewRequest, _ option: SnoozeOption) {
        attention.snoozes[Attention.snoozeKey(for: request, option)] = option.endDate(from: .now)
    }

    /// From a notification's snooze button, which only knows the request's key.
    func snooze(key: String, _ option: SnoozeOption) {
        if let request = requests.first(where: { Attention.key(for: $0) == key }) {
            snooze(request, option)
        } else {
            attention.snoozes[key] = option.endDate(from: .now)
        }
    }

    func unsnooze(_ request: ReviewRequest) {
        attention.snoozes[Attention.key(for: request)] = nil
        attention.snoozes[Attention.foreverKey(for: request)] = nil
    }

    // MARK: GitHub

    func refresh() async {
        guard !isDemo else { return }
        // A refresh asked for mid-fetch (e.g. right after saving a token) runs once that fetch ends.
        if isLoading {
            refreshAgain = true
            return
        }
        isLoading = true
        defer { isLoading = false }
        repeat {
            refreshAgain = false
            await fetchOnce()
        } while refreshAgain
        evaluate()
        cleanUpReviews()
        await checkForUpdate()
    }

    /// Checks a pasted token before saving it, so a typo doesn't replace a working login.
    /// Returns an error message, or nil when connected.
    func connect(token: String) async -> String? {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return "Paste a token first." }
        do {
            _ = try await GitHubClient(token: token).fetchReviewRequests()
        } catch {
            return error.localizedDescription
        }
        Keychain.save(token)
        await refresh()
        return nil
    }

    func removeSavedToken() async {
        Keychain.delete()
        await refresh()
    }

    private func fetchOnce() async {
        let (token, source) = await TokenProvider.resolve()
        tokenSource = source
        guard let token else {
            requests = []
            reviewed = []
            login = nil
            errorMessage = "Not connected to GitHub. Open Settings to connect."
            return
        }
        do {
            let snapshot = try await GitHubClient(token: token).fetchReviewRequests()
            requests = snapshot.requests
            reviewed = snapshot.reviewed
            login = snapshot.login
            lastUpdated = .now
            errorMessage = nil
        } catch {
            // Keep showing the last good list; a flaky network shouldn't empty it.
            if error as? GitHubError == .unauthorized { login = nil }
            errorMessage = error.localizedDescription
        }
    }

    private func pollForever() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: pollInterval)
        }
    }

    // MARK: Notifications

    func refreshNotificationStatus() async {
        notificationStatus = await Notifier.authorizationStatus()
    }

    func requestNotifications() async {
        await Notifier.requestAuthorization()
        await refreshNotificationStatus()
    }

    /// Runs after every refresh, even a failed one, so snoozes still end while offline.
    private func evaluate() {
        guard let notifier, lastUpdated != nil else { return }
        var state = attention
        let nudges = Attention.evaluate(requests, state: &state, settings: settings, now: .now)
        attention = state

        for nudge in nudges {
            switch nudge {
            case .newRequest(let request):
                guard notifyNewRequests else { continue }
                notifier.post(request, kind: "new", title: "Review requested · \(request.repository)",
                              body: "\(request.author): \(request.title)")
            case .reminder(let request):
                let waited = Attention.waitingLabel(since: request.requestedAt, now: .now)
                notifier.post(request, kind: "reminder", title: "Waiting on you for \(waited)",
                              body: "\(request.repository)#\(request.number): \(request.title)")
            case .snoozeEnded(let request):
                guard notifySnoozeEnded else { continue }
                notifier.post(request, kind: "snooze", title: "Snoozed review is back",
                              body: "\(request.repository)#\(request.number): \(request.title)")
            }
        }
    }

    private func persistAttention() {
        guard !isDemo else { return }
        defaults.set(Array(attention.remindedKeys), forKey: "remindedKeys")
        defaults.set(attention.snoozes, forKey: "snoozes")
    }
}
