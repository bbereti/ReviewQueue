import SwiftUI

/// Shown on first launch (see `defaultLaunchBehavior` in the app), and from Settings › General.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, connect, review, preferences }

    let store: ReviewStore
    @State private var step: Step
    /// Which way the steps slide: forward pushes in from the right, Back from the left.
    @State private var forward = true
    @AppStorage("hasOnboarded") private var hasOnboarded = false
    @Environment(\.dismissWindow) private var dismissWindow

    init(store: ReviewStore, step: Step = .welcome) {
        self.store = store
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                .clipped()
            Divider()
            HStack {
                progressDots
                Spacer()
                if step != .welcome {
                    Button("Back") { go(to: Step(rawValue: step.rawValue - 1)!) }
                }
                Button(step == .preferences ? "Done" : "Continue", action: next)
                    .keyboardShortcut(.defaultAction)
                    // There's nothing to show without a GitHub connection.
                    .disabled(step == .connect && store.login == nil)
            }
            .padding(16)
        }
        .frame(width: 500, height: 400)
        .keepsAppInDock()
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome:
            VStack(spacing: 28) {
                MenuBarIllustration()
                heading(
                    "ReviewQueue lives in your menu bar",
                    "Click its icon to see every pull request waiting for your review. The number is how many are waiting on you.")
            }
        case .connect:
            VStack(spacing: 4) {
                heading(
                    "Connect GitHub",
                    "ReviewQueue only reads from GitHub. If you've signed in with the GitHub CLI, there's nothing to do.")
                Form { GitHubConnection(store: store) }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    // Forms fill all the height they get; size to content so the step centers.
                    .fixedSize(horizontal: false, vertical: true)
            }
            .task { if store.login == nil { await store.refresh() } }
        case .review:
            VStack(spacing: 4) {
                heading(
                    "Review with Claude",
                    "Hover a pull request and click Clawd: Claude Code reviews it in its own checkout, and the score shows up in the list.")
                Form {
                    Section {
                        ReviewRunnerPicker(store: store)
                    }
                    if store.reviewRunner != .off {
                        Section {
                            ReviewPromptField(store: store)
                            LabeledContent("Your clones") {
                                VStack(alignment: .trailing, spacing: 2) {
                                    HStack {
                                        Text(store.reviewRoots.joined(separator: ", "))
                                        Button("Add…") { CloneFolders.add(to: store) }
                                    }
                                    ClonesFound(roots: store.reviewRoots)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
                .animation(.snappy, value: store.reviewRunner)
            }
        case .preferences:
            VStack(spacing: 4) {
                heading(
                    "Don't let reviews slip",
                    "Get a heads-up when someone requests your review, and a reminder when one has waited too long.")
                Form {
                    NotificationPermissionRow(store: store)
                    ReminderPicker(store: store)
                    TeamRequestsToggle(store: store)
                    LaunchAtLoginToggle()
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func heading(_ title: String, _ message: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title2.bold())
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var progressDots: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { item in
                Capsule()
                    .fill(item == step ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: item == step ? 18 : 7, height: 7)
            }
        }
        .animation(.snappy, value: step)
    }

    private func next() {
        if let following = Step(rawValue: step.rawValue + 1) {
            go(to: following)
        } else {
            hasOnboarded = true
            dismissWindow(id: "onboarding")
        }
    }

    private func go(to newStep: Step) {
        forward = newStep.rawValue > step.rawValue
        // Change the step on the next tick: the outgoing step has to re-render with the new
        // direction first, or it would slide out the way the previous change went.
        Task { @MainActor in
            withAnimation(.snappy(duration: 0.35)) { step = newStep }
        }
    }
}

/// A mock menu bar with our icon highlighted and an arrow pointing at it.
private struct MenuBarIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bob = false

    var body: some View {
        HStack(spacing: 16) {
            Spacer()
            Image(systemName: "wifi")
            Image(systemName: "battery.75percent")
            HStack(spacing: 3) {
                Image("pr-open").renderingMode(.template).resizable().frame(width: 14, height: 14)
                Text(verbatim: "2")
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.25), in: RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .bottom) {
                Image(systemName: "arrow.up")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .offset(y: bob ? 34 : 40)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(), value: bob)
            }
            Text("Fri 9:41")
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 14)
        .frame(width: 340, height: 28)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        .padding(.bottom, 36)
        .onAppear { bob = true }
    }
}
