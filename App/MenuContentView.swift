import ReviewCore
import SwiftUI

struct MenuContentView: View {
    let store: ReviewStore
    @Environment(\.openSettings) private var openSettings
    @State private var spinning = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = store.errorMessage {
                VStack(spacing: 0) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    Divider()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            list
        }
        .frame(width: 400)
        .animation(.snappy, value: store.errorMessage)
    }

    private var header: some View {
        HStack {
            Text("Reviews").font(.headline)
            Spacer()
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
                    // Also spins during background polls, so you can see it working.
                    .symbolEffect(.rotate.wholeSymbol, options: .repeat(.continuous), isActive: spinning || store.isLoading)
            }
            .help(refreshHelp)
            Menu {
                if let update = store.update {
                    Button(store.isUpdating ? "Updating…" : "Update to v\(update.version)") {
                        Task { await store.installUpdate() }
                    }
                    .disabled(store.isUpdating)
                    Divider()
                }
                Button("Settings…") {
                    // The dropdown only closes by itself when another app takes focus, and
                    // Settings is our own window, so close it here.
                    NSApp.keyWindow?.close()
                    openSettings()
                    NSApp.activate()
                }
                .keyboardShortcut(",")
                Divider()
                Button("Quit ReviewQueue") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .overlay(alignment: .topTrailing) {
                        if store.update != nil {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: 2, y: -2)
                        }
                    }
                    .help(store.update.map { "Version \($0.version) is available" } ?? "More")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(IconButtonStyle())
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var refreshHelp: String {
        guard let updated = store.lastUpdated else { return "Refresh" }
        return "Refresh (updated \(updated.formatted(.relative(presentation: .named))))"
    }

    /// Keeps the icon spinning for at least one turn, so a fast refresh doesn't just flicker.
    private func refresh() {
        guard !spinning else { return }
        spinning = true
        Task {
            async let minimumSpin: Void = Task.sleep(for: .seconds(0.8))
            await store.refresh()
            try? await minimumSpin
            spinning = false
        }
    }

    @ViewBuilder private var list: some View {
        if store.requests.isEmpty && store.reviewed.isEmpty {
            AllClear().padding(.vertical, 32)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if store.direct.isEmpty && store.team.isEmpty {
                        AllClear()
                            .padding(.vertical, 20)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                    section("Requested from you", store.direct, key: "showDirect")
                    section("From your teams", store.team, key: "showTeam")
                    section("Reviewed by you", store.reviewed, key: "showReviewed")
                    section("Snoozed", store.snoozed, key: "showSnoozed", expandedByDefault: false)
                    section("Waiting over \(store.hideAfterDays) days", store.stale, key: "showStale", expandedByDefault: false)
                }
                .padding(.vertical, 4)
                // Rows slide in and out when a refresh or a snooze changes the list.
                .animation(.snappy, value: (store.requests + store.reviewed).map(\.id))
                .animation(.snappy, value: store.attention.snoozes)
            }
            // Grow with the content, but never taller than this.
            .frame(maxHeight: 480)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func section(
        _ title: String, _ requests: [ReviewRequest], key: String, expandedByDefault: Bool = true
    ) -> some View {
        if !requests.isEmpty {
            CollapsibleSection(title: title, count: requests.count, key: key, expandedByDefault: expandedByDefault) {
                ForEach(requests) { request in
                    RequestRow(request: request, store: store)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }
}

struct RequestRow: View {
    let request: ReviewRequest
    let store: ReviewStore
    @State private var hovering = false

    private var snoozedUntil: Date? { store.snoozeEnd(for: request) }
    private var run: ReviewRun? { store.reviewRuns[request.id] }

    private var isOverdue: Bool {
        guard store.reminderHours > 0, let requestedAt = request.requestedAt else { return false }
        return Date.now.timeIntervalSince(requestedAt) >= TimeInterval(store.reminderHours * 3600)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            stateIcon.padding(.top, 2)
            details
            Spacer(minLength: 8)
            // The hidden copy of the buttons keeps their width free, so the overlay below
            // never covers the title while the time stays at the edge.
            ZStack(alignment: .topTrailing) {
                hoverButtons.hidden().accessibilityHidden(true)
                trailingLabel.opacity(hovering ? 0 : 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(request.url) }
        // On hover the buttons take the time's place, centered in the row. They win the click over the row's tap.
        .overlay(alignment: .trailing) {
            hoverButtons
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.07) : .clear)
        .opacity(snoozedUntil == nil ? 1 : 0.6)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.snappy, value: run)
        .onHover { hovering = $0 }
        .contextMenu { contextMenu }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(request.title)
                .lineLimit(2)
                .foregroundStyle(request.isDraft ? .secondary : .primary)
            HStack(spacing: 4) {
                // verbatim: Text's string interpolation would format the PR number as "1 204".
                Text(verbatim: "\(request.repository)#\(request.number) · \(request.author)")
                ciIcon
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            tags
        }
    }

    @ViewBuilder private var trailingLabel: some View {
        if let review = request.myReview {
            Text(changesLabel(review))
                .font(.callout.weight(review.hasChanges ? .semibold : .regular))
                .foregroundStyle(review.hasChanges ? Color.accentColor : .secondary)
                .help(review.submittedAt.map {
                    "Since your review on \($0.formatted(date: .abbreviated, time: .shortened))"
                } ?? "Since your review")
        } else if let snoozedUntil {
            Group {
                if snoozedUntil == .distantFuture {
                    Text("Forever")
                } else {
                    Text(snoozedUntil, format: .dateTime.weekday(.abbreviated).hour().minute())
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(snoozedUntil == .distantFuture ? "Snoozed until you're asked directly" : "Snoozed until then")
        } else {
            Text(Attention.waitingLabel(since: request.requestedAt, now: .now))
                .font(.callout.monospacedDigit().weight(isOverdue ? .semibold : .regular))
                .foregroundStyle(isOverdue ? .orange : .secondary)
                .help("Waiting for your review")
        }
    }

    private var hoverButtons: some View {
        HStack(spacing: 2) {
            // Nothing to start or open while a review runs; the badge shows what's happening.
            if (store.reviewRunner != .off || run != nil) && !isReviewing { reviewButton }
            // PRs you already reviewed aren't in the badge, so there's nothing to snooze.
            if request.myReview == nil { snoozeControl }
        }
        .font(.system(size: 15))
        .buttonStyle(IconButtonStyle(size: 26))
    }

    /// Starts a review when there's none for the PR's current commit, else opens it in Claude.
    /// Click: start the default number of reviews, or open the one that's there.
    /// ⌃-click (or right-click): pick how many reviews to start this time.
    private var reviewButton: some View {
        let start = startsFresh
        return Button {
            start ? startReview() : store.openReview(request)
        } label: {
            Sprite(name: .clawd, size: 20)
        }
        .help(start ? "Review with Claude. ⌃-click to pick how many." : "Open the review in Claude. ⌃-click to start again.")
        .contextMenu { startMenu }
    }

    private var isReviewing: Bool { [.preparing, .running].contains(run?.phase) }

    /// No review of the PR's current commit yet (or it failed), so clicking starts one.
    private var startsFresh: Bool {
        run.map { [.failed, .stopped].contains($0.phase) || $0.isOutdated(for: request) } ?? true
    }

    @ViewBuilder private var startMenu: some View {
        ForEach(1...ReviewRun.maxThreads, id: \.self) { count in
            Button("\(count) \(count == 1 ? "Review" : "Reviews")\(count == store.reviewsPerPR ? " (default)" : "")") {
                startReview(count: count)
            }
        }
        // Starting over while threads run would swap their files out from under them.
        .disabled(store.reviewRunner == .off || [.preparing, .running].contains(run?.phase))
    }

    private func threadTitle(_ index: Int, in run: ReviewRun) -> String {
        let thread = run.threads[index]
        let state = switch thread.phase {
        case .running: "reviewing"
        case .failed: "failed"
        case .stopped: "stopped"
        case .done: thread.score.map(String.init) ?? "done"
        }
        return "Review \(index + 1) · \(state)"
    }

    private func changesLabel(_ review: ReviewRequest.MyReview) -> String {
        switch review.newCommits {
        case 0: "No changes"
        case 1: "1 new commit"
        case let count?: "\(count) new commits"
        case nil: "Updated"
        }
    }

    private func startReview(count: Int? = nil) {
        Task { await store.startReview(request, count: count) }
    }

    @ViewBuilder private var snoozeControl: some View {
        if snoozedUntil != nil {
            Button { store.unsnooze(request) } label: {
                Image(systemName: "bell.slash")
            }
            .help("Unsnooze")
        } else {
            Menu {
                snoozeButtons
            } label: {
                Image(systemName: "bell")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Snooze")
        }
    }

    @ViewBuilder private var snoozeButtons: some View {
        ForEach(SnoozeOption.allCases) { option in
            Button(option.title) { store.snooze(request, option) }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button("Open in Browser") { NSWorkspace.shared.open(request.url) }
        Button("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(request.url.absoluteString, forType: .string)
        }
        Divider()
        if let run, !run.threads.isEmpty {
            // A background review opens once it's done; see `openReview`.
            let background = run.headless == true
            if run.threads.count == 1 {
                Button("Open Review in Claude") { store.openReview(request) }
                    .disabled(background && run.phase == .running)
            } else {
                Menu("Open Review in Claude") {
                    ForEach(run.threads.indices, id: \.self) { index in
                        Button(threadTitle(index, in: run)) { store.openReview(request, thread: index) }
                            .disabled(background && run.threads[index].phase == .running)
                    }
                }
            }
            if run.runsInCLI && run.phase == .running {
                Button("Stop Review") { store.stopReview(request) }
            }
        }
        if store.reviewRunner != .off {
            Menu(startsFresh ? "Review with Claude" : "Re-run Review") { startMenu }
        }
        if request.myReview == nil {
            Divider()
            if snoozedUntil != nil {
                Button("Unsnooze") { store.unsnooze(request) }
            } else {
                Menu("Snooze") { snoozeButtons }
            }
        }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Text(verbatim: "+\(request.additions)").foregroundStyle(Color.ghOpen)
                Text(verbatim: "−\(request.deletions)").foregroundStyle(Color.ghFailure)
            }
            .monospacedDigit()
            if let run {
                ReviewBadge(run: run, outdated: run.isOutdated(for: request), replay: hovering) {
                    [.failed, .stopped].contains(run.phase)
                        ? startReview(count: max(run.threads.count, 1)) : store.openReview(request)
                }
                .transition(.scale.combined(with: .opacity))
            }
            if request.isDraft { Tag(text: "Draft", color: .gray) }
            if request.hasConflicts { Tag(text: "Conflicts", color: .red) }
            // On PRs you reviewed, your own verdict; elsewhere the PR's overall decision.
            if let review = request.myReview {
                switch review.verdict {
                case .approved: Tag(text: "You approved", color: .green)
                case .changesRequested: Tag(text: "You requested changes", color: .orange)
                case .commented: Tag(text: "You commented", color: .gray)
                case .dismissed: Tag(text: "Your review was dismissed", color: .gray)
                }
            } else {
                switch request.decision {
                case .approved: Tag(text: "Approved", color: .green)
                case .changesRequested: Tag(text: "Changes requested", color: .orange)
                case .none: EmptyView()
                }
            }
            if case .team(let names) = request.kind, !names.isEmpty {
                Tag(text: names.joined(separator: ", "), color: .blue)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private var stateIcon: some View {
        if request.isDraft {
            Octicon(name: "pr-draft", color: .ghDraft).help("Draft pull request")
        } else {
            Octicon(name: "pr-open", color: .ghOpen).help("Open pull request")
        }
    }

    /// Same check / x / dot GitHub shows next to a PR in its lists.
    @ViewBuilder private var ciIcon: some View {
        switch request.ci {
        case .success: Octicon(name: "ci-success", color: .ghOpen, size: 12).help("Checks passed")
        case .failure: Octicon(name: "ci-failure", color: .ghFailure, size: 12).help("Checks failing")
        case .pending: Octicon(name: "ci-pending", color: .ghPending, size: 12).help("Checks running")
        case .none: EmptyView()
        }
    }
}

/// The dropdown's icon buttons and menus: a soft highlight on hover and a darker one while
/// pressed, so they read as buttons. Menus pick it up too, through `.menuStyle(.button)`.
struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 24

    func makeBody(configuration: Configuration) -> some View {
        Highlighted(configuration: configuration, size: size)
    }

    private struct Highlighted: View {
        let configuration: Configuration
        let size: CGFloat
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            configuration.label
                .frame(width: size, height: size)
                .background(Color.primary.opacity(configuration.isPressed ? 0.18 : hovering ? 0.1 : 0), in: shape)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// A section title that folds its rows away when clicked. Each section remembers this
/// across launches. Folding only hides rows; the badge still counts them.
private struct CollapsibleSection<Rows: View>: View {
    let title: String
    let count: Int
    @AppStorage private var expanded: Bool
    @ViewBuilder let rows: Rows

    init(title: String, count: Int, key: String, expandedByDefault: Bool, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.count = count
        _expanded = AppStorage(wrappedValue: expandedByDefault, key)
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                HStack(spacing: 4) {
                    Text("\(title) · \(count)")
                        .contentTransition(.numericText())
                        .textCase(.uppercase)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded { rows }
        }
    }
}

/// The local review's state in a row's tags: a spinner while it runs, then the verdict.
private struct ReviewBadge: View {
    let run: ReviewRun
    let outdated: Bool
    /// Hovering the row plays the verdict's Clawd again.
    let replay: Bool
    let action: () -> Void

    /// Preparing, or reviewing in the background, there's nothing to click yet: the session
    /// can be opened once the review is done.
    private var isStatusOnly: Bool {
        run.phase == .preparing || (run.phase == .running && run.headless == true)
    }

    var body: some View {
        if isStatusOnly {
            label
        } else {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .help(help)
        }
    }

    private var label: some View {
            HStack(spacing: 3) {
                switch run.phase {
                case .preparing:
                    Sprite(name: .working, size: 16)
                    Text("Preparing")
                case .running:
                    Sprite(name: .working, size: 16)
                    Text("Reviewing")
                    if run.threads.count > 1 {
                        Text(verbatim: "\(run.finishedThreads)/\(run.threads.count)")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                case .done:
                    Sprite(name: verdictSprite, size: 16, playback: .once, replay: replay)
                        .saturation(outdated ? 0 : 1)
                        .opacity(outdated ? 0.6 : 1)
                    if let score = run.score {
                        Text(verbatim: "\(score)").monospacedDigit().contentTransition(.numericText())
                        if run.threads.count > 1 { Text(verbatim: "×\(run.threads.count)").opacity(0.7) }
                        if run.reviewersDisagree { Text(verbatim: "≠").fontWeight(.bold) }
                    } else {
                        Text("Reviewed")
                    }
                    // Short, so the badge fits next to the other tags; the tooltip says what it means.
                    if outdated { Image(systemName: "clock.arrow.circlepath") }
                case .stopped:
                    Sprite(name: .stopped, size: 16)
                    Text("Stopped")
                case .failed:
                    Image(systemName: "xmark.circle.fill")
                    Text("Review failed")
                }
            }
            .lineLimit(1)
            .fixedSize()  // the verdict matters more than the tags after it, so those shrink first
            .padding(.leading, run.phase == .failed ? 5 : 3)
            .padding(.trailing, 6)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    /// LGTM for 90+, OK for 75–89, NG below. A review without a score gets plain Clawd.
    private var verdictSprite: Sprite.Name {
        switch run.score {
        case (90...)?: .lgtm
        case (75..<90)?: .ok
        case _?: .ng
        case nil: .clawd
        }
    }

    /// The bouncer skill's bands: 90+ merge, 75+ small follow-ups, 50+ not yet, below that no.
    private var color: Color {
        switch run.phase {
        case .preparing, .running, .stopped: .secondary
        case .failed: .ghFailure
        case .done:
            if outdated { .secondary } else {
                switch run.score ?? -1 {
                case 90...: .ghOpen
                case 75..<90: .ghPending
                case 50..<75: .orange
                case 0..<50: .ghFailure
                default: .secondary
                }
            }
        }
    }

    private var help: String {
        switch run.phase {
        case .preparing: return "Checking out the PR…"
        case .running: return "Claude is reviewing. Click to watch."
        case .stopped: return "You stopped this review. Click to run it again, or right-click to open it."
        case .failed: return "\(run.failure ?? "Something went wrong.") Click to try again."
        case .done:
            var lines: [String] = []
            if run.threads.count > 1 {
                lines.append("Lowest of \(run.threads.count) reviews: \(run.scores.map(String.init).joined(separator: " · "))")
                if run.reviewersDisagree { lines.append("They disagree, so read them side by side (right-click).") }
                let failed = run.threads.filter { $0.phase == .failed }.count
                if failed > 0 { lines.append("\(failed) of \(run.threads.count) failed.") }
            }
            lines.append(outdated
                ? "This reviewed an older commit. Click Clawd to review the new one."
                : "Click to open the lowest-scoring review in Claude.")
            return lines.joined(separator: "\n")
        }
    }
}

/// Bounces its checkmark whenever it appears: a small reward for an empty queue.
private struct AllClear: View {
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle")
                .font(.largeTitle)
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: appeared)
            Text("Nothing is waiting on you").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .onAppear { appeared.toggle() }
    }
}

/// A GitHub Octicon from the asset catalog (MIT, github.com/primer/octicons).
struct Octicon: View {
    let name: String
    let color: Color
    var size: CGFloat = 16

    var body: some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .frame(width: size, height: size)
            .foregroundStyle(color)
    }
}

/// GitHub's Primer colors, with their light and dark variants.
extension Color {
    static let ghOpen = dynamic(light: 0x1A7F37, dark: 0x3FB950)
    static let ghDraft = dynamic(light: 0x59636E, dark: 0x9198A1)
    static let ghFailure = dynamic(light: 0xD1242F, dark: 0xF85149)
    static let ghPending = dynamic(light: 0x9A6700, dark: 0xD29922)

    private static func dynamic(light: Int, dark: Int) -> Color {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        })
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}
