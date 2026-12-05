import ReviewCore
import SwiftUI

struct MenuContentView: View {
    let store: ReviewStore
    @Environment(\.openSettings) private var openSettings
    @AppStorage("showSnoozed") private var showSnoozed = false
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
            Divider()
            footer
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
            .help("Refresh")
            Button {
                // The dropdown only closes by itself when another app takes focus, and
                // Settings is our own window, so close it here. It's the key window while
                // you click in it, so grab it before Settings becomes key.
                NSApp.keyWindow?.close()
                openSettings()
                NSApp.activate()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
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
        if store.requests.isEmpty {
            AllClear().padding(.vertical, 32)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if store.direct.isEmpty && store.team.isEmpty {
                        AllClear()
                            .padding(.vertical, 20)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                    section("Requested from you", store.direct)
                    section("From your teams", store.team)
                    snoozedSection
                }
                .padding(.vertical, 4)
                // Rows slide in and out when a refresh or a snooze changes the list.
                .animation(.snappy, value: store.requests.map(\.id))
                .animation(.snappy, value: store.attention.snoozes)
            }
            // Grow with the content, but never taller than this.
            .frame(maxHeight: 480)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func section(_ title: String, _ requests: [ReviewRequest]) -> some View {
        if !requests.isEmpty {
            sectionTitle("\(title) · \(requests.count)")
            ForEach(requests) { request in
                RequestRow(request: request, store: store)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder private var snoozedSection: some View {
        let snoozed = store.snoozed
        if !snoozed.isEmpty {
            Button { withAnimation(.snappy) { showSnoozed.toggle() } } label: {
                HStack(spacing: 4) {
                    sectionTitle("Snoozed · \(snoozed.count)")
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showSnoozed ? 90 : 0))
                        .padding(.top, 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showSnoozed {
                ForEach(snoozed) { request in
                    RequestRow(request: request, store: store)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .contentTransition(.numericText())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.leading, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private var footer: some View {
        HStack {
            if let updated = store.lastUpdated {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text("Updated \(updated, format: .relative(presentation: .named))")
                }
            }
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct RequestRow: View {
    let request: ReviewRequest
    let store: ReviewStore
    @State private var hovering = false

    private var snoozedUntil: Date? { store.snoozeEnd(for: request) }

    private var isOverdue: Bool {
        guard store.reminderHours > 0, let requestedAt = request.requestedAt else { return false }
        return Date.now.timeIntervalSince(requestedAt) >= TimeInterval(store.reminderHours * 3600)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // Only this part opens the PR, so clicks on the snooze control don't.
            HStack(alignment: .top, spacing: 10) {
                stateIcon.padding(.top, 2)
                details
                Spacer(minLength: 8)
                trailingLabel
            }
            .contentShape(Rectangle())
            .onTapGesture { NSWorkspace.shared.open(request.url) }

            snoozeControl
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.07) : .clear)
        .opacity(snoozedUntil == nil ? 1 : 0.6)
        .animation(.easeOut(duration: 0.15), value: hovering)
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
        if let snoozedUntil {
            Text(snoozedUntil, format: .dateTime.weekday(.abbreviated).hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Snoozed until then")
        } else {
            Text(Attention.waitingLabel(since: request.requestedAt, now: .now))
                .font(.callout.monospacedDigit().weight(isOverdue ? .semibold : .regular))
                .foregroundStyle(isOverdue ? .orange : .secondary)
                .help("Waiting for your review")
        }
    }

    @ViewBuilder private var snoozeControl: some View {
        if snoozedUntil != nil {
            Button { store.unsnooze(request) } label: {
                Image(systemName: "bell")
            }
            .buttonStyle(.borderless)
            .help("Unsnooze")
        } else {
            Menu {
                snoozeButtons
            } label: {
                Image(systemName: "clock")
            }
            .menuStyle(.borderlessButton)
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
        if snoozedUntil != nil {
            Button("Unsnooze") { store.unsnooze(request) }
        } else {
            Menu("Snooze") { snoozeButtons }
        }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            Text(verbatim: "+\(request.additions) −\(request.deletions)")
                .monospacedDigit()
            if request.isDraft { Tag(text: "Draft", color: .gray) }
            if request.hasConflicts { Tag(text: "Conflicts", color: .red) }
            switch request.decision {
            case .approved: Tag(text: "Approved", color: .green)
            case .changesRequested: Tag(text: "Changes requested", color: .orange)
            case .none: EmptyView()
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
