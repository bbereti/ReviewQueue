import AppKit
import ReviewCore

/// The local review of one PR: one or more full, independent review threads, each in its own
/// worktree and Claude session. Several reviews agreeing is what makes a verdict trustworthy.
struct ReviewRun: Codable, Equatable {
    enum Phase { case preparing, running, done, stopped, failed }

    struct Thread: Codable, Equatable {
        /// `stopped`: you stopped it in Claude. Not an error, so it isn't shown as one.
        enum Phase: String, Codable { case running, done, stopped, failed }

        var phase: Phase = .running
        var worktree: String
        /// The app's session ("local_…") or the CLI's session id. Once found, it sticks,
        /// so another chat started in the same folder can't take its place.
        var sessionID: String?
        /// The CLI's process while it runs.
        var pid: Int32?
        var score: Int?
        var error: String?
    }

    /// The most threads one PR gets.
    static let maxThreads = 3

    /// Nil for reviews saved before the CLI option existed: those ran in the app.
    var runner: ReviewRunner?
    /// An app review the claude command ran in the background. The app's links can only
    /// prefill a message, so when the command is signed in it does the work, and the app
    /// imports the session when you open it.
    var headless: Bool?
    /// Followed through the claude command's process and transcript, not the app's records.
    var runsInCLI: Bool { runner == .cli || headless == true }
    /// The commit that was reviewed. A newer head on the PR makes the review outdated.
    var headSHA: String
    var number: Int
    var startedAt: Date
    var repoPath: String?
    /// True while the PR is being checked out, before any thread starts.
    var preparing = true
    var threads: [Thread] = []
    /// Why it failed before any thread could start.
    var error: String?
    /// Set while the PR is gone from the list; the worktrees are removed a few days later.
    var missingSince: Date?

    var phase: Phase {
        if preparing { return .preparing }
        if threads.contains(where: { $0.phase == .running }) { return .running }
        if threads.contains(where: { $0.phase == .done }) { return .done }
        return threads.contains(where: { $0.phase == .stopped }) ? .stopped : .failed
    }

    var scores: [Int] { threads.compactMap(\.score) }
    /// The headline score is the lowest: if any full review says "not yet", that's what counts.
    var score: Int? { scores.min() }
    /// Reviews this far apart are worth reading side by side.
    var reviewersDisagree: Bool { (scores.max() ?? 0) - (scores.min() ?? 0) > 15 }
    var finishedThreads: Int { threads.filter { $0.phase != .running }.count }
    var failure: String? { error ?? threads.first { $0.phase == .failed }?.error }

    /// The thread to open by default: the one with the headline score.
    var headlineThread: Int? {
        threads.indices.min { (threads[$0].score ?? 101) < (threads[$1].score ?? 101) }
    }

    func isOutdated(for request: ReviewRequest) -> Bool {
        !request.headSHA.isEmpty && !headSHA.isEmpty && headSHA != request.headSHA
    }
}

extension ReviewStore {
    /// Starts `count` full reviews of the PR (the Settings default when nil), each in its own
    /// worktree and session. Running it again moves the worktrees to the PR's newest commit.
    func startReview(_ request: ReviewRequest, count: Int? = nil) async {
        // Starting over while threads run would swap their files out from under them.
        guard ![.preparing, .running].contains(reviewRuns[request.id]?.phase) else { return }

        let runner = reviewRunner
        guard runner != .off else { return }
        let count = min(max(count ?? reviewsPerPR, 1), ReviewRun.maxThreads)
        var run = ReviewRun(runner: runner, headSHA: request.headSHA, number: request.number, startedAt: .now)
        guard !isDemo else {
            run.headless = true
            reviewRuns[request.id] = run
            return await fakeReview(request, count: count)
        }
        reviewRuns[request.id] = run

        do {
            let claude = ClaudeCLI.executable
            switch runner {
            case .app: guard ClaudeApp.isInstalled else { throw LocalReviewError.claudeAppMissing }
            case .cli: guard claude != nil else { throw LocalReviewError.claudeCLIMissing }
            case .off: return
            }
            guard let repo = await LocalRepos.find(request.repository, in: reviewRoots) else {
                throw LocalReviewError.noCheckout(repository: request.repository)
            }
            let worktrees = try await Worktrees.prepare(repo: repo, request: request, count: count)
            run.repoPath = repo.path
            run.startedAt = .now
            let prompt = ReviewPrompt.render(reviewTemplate, for: request)
            if runner == .app, claude != nil, await ClaudeCLI.isSignedIn() == true { run.headless = true }
            for worktree in worktrees {
                var thread = ReviewRun.Thread(worktree: worktree.path)
                if run.runsInCLI, let claude {
                    let sessionID = UUID().uuidString.lowercased()
                    thread.pid = try ClaudeCLI.start(claude, in: worktree, prompt: prompt, sessionID: sessionID)
                    thread.sessionID = sessionID
                } else if !ClaudeApp.startSession(in: worktree, prompt: prompt) {
                    throw LocalReviewError.claudeAppMissing
                }
                run.threads.append(thread)
            }
        } catch {
            run.error = error.localizedDescription
        }
        run.preparing = false
        reviewRuns[request.id] = run
        Task { await trackReviews() }
    }

    /// Opens one thread in Claude: `thread`, or the one with the headline score.
    func openReview(_ request: ReviewRequest, thread index: Int? = nil) {
        guard let run = reviewRuns[request.id], let index = index ?? run.headlineThread,
              run.threads.indices.contains(index) else {
            if let claude = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!) {
                NSWorkspace.shared.openApplication(at: claude, configuration: .init())
            }
            return
        }
        let thread = run.threads[index]
        if run.headless == true {
            // Opening it mid-review would have the app and the background run writing one conversation.
            guard thread.phase != .running, let session = thread.sessionID else { return }
            Task { await ClaudeApp.openCLISession(session) }
        } else if run.runner == .cli {
            if let session = thread.sessionID {
                ClaudeCLI.open(sessionID: session, in: URL(fileURLWithPath: thread.worktree))
            }
        } else if let session = thread.sessionID {
            ClaudeApp.openSession(session)
        } else if let claude = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "claude://")!) {
            NSWorkspace.shared.openApplication(at: claude, configuration: .init())
        }
    }

    /// Follows running threads until their sessions finish. One loop at a time; it ends
    /// when nothing is running, and `startReview` / launch start it again.
    func trackReviews() async {
        guard !isTrackingReviews else { return }
        isTrackingReviews = true
        defer { isTrackingReviews = false }

        while reviewRuns.values.contains(where: { $0.phase == .running }) {
            for (id, run) in reviewRuns where run.phase == .running {
                var updated = run
                for index in run.threads.indices where run.threads[index].phase == .running {
                    updated.threads[index] = await check(run.threads[index], of: run)
                }
                guard updated != run, reviewRuns[id] == run else { continue }  // skip if re-run meanwhile
                reviewRuns[id] = updated
                // No notification for a review you stopped yourself.
                if updated.phase == .done || updated.phase == .failed { notifyReviewDone(id: id, run: updated) }
            }
            try? await Task.sleep(for: .seconds(4))
        }
    }

    private func check(_ thread: ReviewRun.Thread, of run: ReviewRun) async -> ReviewRun.Thread {
        if run.runsInCLI { return await checkCLI(thread) }
        var thread = thread
        // The link opens the session a moment after we ask, so allow some clock slack.
        guard let session = await ClaudeApp.session(
            in: URL(fileURLWithPath: thread.worktree), startedAfter: run.startedAt.addingTimeInterval(-30),
            id: thread.sessionID
        ) else {
            // If the prompt only gets prefilled and never sent, stop waiting at some point.
            if Date.now.timeIntervalSince(run.startedAt) > 30 * 60 {
                thread.phase = .failed
                thread.error = "The Claude session never started."
            }
            return thread
        }
        thread.sessionID = session.localID
        thread.score = await ClaudeApp.latestScore(of: session) ?? thread.score
        if thread.score != nil || (session.completedTurns > 0 && !session.turnOpen) {
            thread.phase = .done
        } else if await Transcripts.wasStopped(sessionIDs: session.cliSessionIDs) {
            thread.phase = .stopped
        }
        return thread
    }

    /// A CLI thread is done when its process exits; the verdict may show up before that.
    private func checkCLI(_ thread: ReviewRun.Thread) async -> ReviewRun.Thread {
        guard let sessionID = thread.sessionID else { return thread }
        var thread = thread
        thread.score = await Transcripts.latestScore(sessionIDs: [sessionID]) ?? thread.score
        if thread.score != nil {
            thread.phase = .done
        } else if !(thread.pid.map(ClaudeCLI.isRunning) ?? false) {
            if Transcripts.find(sessionID) != nil {
                thread.phase = .done
            } else {
                thread.phase = .failed
                thread.error = ClaudeCLI.failure(of: sessionID)
            }
        } else {
            return thread  // still running, no verdict yet
        }
        thread.pid = nil
        return thread
    }

    /// One notification once every thread has finished.
    private func notifyReviewDone(id: String, run: ReviewRun) {
        guard notifyReviewFinished, let request = (requests + reviewed).first(where: { $0.id == id }) else { return }
        let scores = run.scores.map(String.init)
        let verdict = switch (run.threads.count, scores.count) {
        case (_, 0): run.phase == .failed ? "failed" : "finished"
        case (1, _): "\(scores[0])/100"
        default: "\(scores.joined(separator: " / ")) (\(run.threads.count) reviews)"
        }
        let session = run.headlineThread.flatMap { run.threads[$0].sessionID }
        let link = switch (run.runner, run.headless) {
        case (.cli, _): request.url
        case (_, true?): session.flatMap(ClaudeApp.importLink) ?? request.url
        default: session.flatMap { URL(string: "claude://code/continue?session=\($0)") } ?? request.url
        }
        notifier?.post(id: "review-\(id)", title: "Review \(verdict) · \(request.repository)#\(request.number)",
                       body: request.title, url: link)
    }

    /// Stops a review running in the background.
    func stopReview(_ request: ReviewRequest) {
        guard var run = reviewRuns[request.id], run.runsInCLI else { return }
        for index in run.threads.indices where run.threads[index].phase == .running {
            run.threads[index].pid.map(ClaudeCLI.stop)
            run.threads[index].phase = .stopped
            run.threads[index].pid = nil
        }
        reviewRuns[request.id] = run
    }

    /// Forgets reviews of PRs that left the list days ago (reviewed, merged or closed)
    /// and removes their worktrees. Only after a good fetch, so being offline removes nothing.
    func cleanUpReviews() {
        guard errorMessage == nil, !isDemo else { return }
        let present = Set((requests + reviewed).map(\.id))
        for (id, run) in reviewRuns {
            if present.contains(id) {
                if run.missingSince != nil { reviewRuns[id]?.missingSince = nil }
            } else if let since = run.missingSince {
                guard Date.now.timeIntervalSince(since) > 3 * 24 * 3600 else { continue }
                reviewRuns[id] = nil
                if let repo = run.repoPath {
                    let worktrees = run.threads.map { URL(fileURLWithPath: $0.worktree) }
                    Task { await Worktrees.remove(worktrees, repo: URL(fileURLWithPath: repo), number: run.number) }
                }
            } else if run.phase != .running && run.phase != .preparing {
                reviewRuns[id]?.missingSince = .now
            }
        }
    }

    /// `make demo`: pretends to review for a few seconds, so the row's states can be seen.
    private func fakeReview(_ request: ReviewRequest, count: Int) async {
        try? await Task.sleep(for: .seconds(1.5))
        reviewRuns[request.id]?.preparing = false
        reviewRuns[request.id]?.threads = (0..<count).map { _ in ReviewRun.Thread(worktree: "") }
        for index in 0..<count {
            try? await Task.sleep(for: .seconds(2))
            reviewRuns[request.id]?.threads[index].phase = .done
            reviewRuns[request.id]?.threads[index].score = Int.random(in: 40...98)
        }
    }
}
