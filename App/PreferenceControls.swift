import ReviewCore
import ServiceManagement
import SwiftUI

// Controls shared by the Settings window and onboarding. Each is meant to sit in a Form.

struct GitHubConnection: View {
    let store: ReviewStore
    @State private var token = ""
    @State private var error: String?
    @State private var connecting = false
    @State private var useDifferentToken = false

    private static let newTokenURL = URL(
        string: "https://github.com/settings/tokens/new?scopes=repo&description=ReviewQueue")!

    var body: some View {
        LabeledContent("GitHub") {
            status
                .transition(.scale(scale: 0.8).combined(with: .opacity))
                .animation(.snappy, value: store.login)
                .animation(.snappy, value: store.isLoading)
        }

        if store.login == nil || useDifferentToken {
            SecureField("Personal access token", text: $token)
                .onSubmit(connect)
            HStack {
                Link("Create a token on GitHub…", destination: Self.newTokenURL)
                    .font(.callout)
                Spacer()
                if connecting { ProgressView().controlSize(.small) }
                Button("Connect", action: connect)
                    .disabled(token.isEmpty || connecting)
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        } else {
            Button("Use a different token…") { useDifferentToken = true }
        }

        if store.tokenSource == .saved {
            Button("Remove saved token") { Task { await store.removeSavedToken() } }
        }
    }

    @ViewBuilder private var status: some View {
        if let login = store.login {
            VStack(alignment: .trailing, spacing: 2) {
                Label("@\(login)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: login)
                Text(store.tokenSource == .saved ? "Saved token" : "GitHub CLI login")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if store.isLoading {
            ProgressView().controlSize(.small)
        } else {
            Text("Not connected").foregroundStyle(.secondary)
        }
    }

    private func connect() {
        guard !token.isEmpty else { return }
        connecting = true
        Task {
            error = await store.connect(token: token)
            connecting = false
            if error == nil {
                token = ""
                useDifferentToken = false
            }
        }
    }
}

struct NotificationPermissionRow: View {
    let store: ReviewStore

    private var isAllowed: Bool {
        [.authorized, .provisional].contains(store.notificationStatus)
    }

    var body: some View {
        LabeledContent {
            Group {
                switch store.notificationStatus {
                case .authorized, .provisional:
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: isAllowed)
                case .denied:
                    Button("Open System Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                default:
                    Button("Allow Notifications") { Task { await store.requestNotifications() } }
                }
            }
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        } label: {
            Text("Notifications")
            if !isAllowed {
                Text("macOS won't show any of them until you allow it.")
            }
        }
        .animation(.snappy, value: store.notificationStatus)
        .task { await store.refreshNotificationStatus() }
    }
}

struct ReminderPicker: View {
    @Bindable var store: ReviewStore
    var title = "Remind me when a review has waited"

    var body: some View {
        Picker(selection: $store.reminderHours) {
            Text("Never").tag(0)
            Text("1 day").tag(24)
            Text("2 days").tag(48)
            Text("3 days").tag(72)
            Text("1 week").tag(168)
        } label: {
            Text(title)
            Text("One reminder per request, so it doesn't nag.")
        }
    }
}

/// Old requests nobody will review leave the badge and go to a folded section.
struct HideOldRequestsPicker: View {
    @Bindable var store: ReviewStore

    var body: some View {
        Picker(selection: $store.hideAfterDays) {
            ForEach([7, 14, 20, 30, 60], id: \.self) { Text("After \($0) days").tag($0) }
            Divider()
            Text("Never").tag(0)
        } label: {
            Text("Set old requests aside")
            Text("They leave the badge and move to a folded section at the bottom. A re-request brings one back.")
        }
    }
}

struct TeamRequestsToggle: View {
    @Bindable var store: ReviewStore

    var body: some View {
        Toggle(isOn: $store.includeTeamRequests) {
            Text("Count team requests in the badge")
            Text("Team requests are always listed. This decides if they count and notify you.")
        }
    }
}

struct LaunchAtLoginToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled
    @State private var error: String?

    var body: some View {
        // A closure, not `set: setEnabled`: passing the method directly crashes the
        // Swift 6.3 compiler (GitHub's runner) when building for Intel.
        Toggle(isOn: Binding(get: { enabled }, set: { setEnabled($0) })) {
            Text("Open at login")
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private func setEnabled(_ newValue: Bool) {
        do {
            try newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

// MARK: Reviewing with Claude (onboarding and Settings › Review)

/// Where reviews run, and what's missing for that choice.
struct ReviewRunnerPicker: View {
    @Bindable var store: ReviewStore
    /// Re-checks what's installed after you install something.
    @State private var checks = 0

    var body: some View {
        Picker("Run reviews in", selection: $store.reviewRunner) {
            ForEach(ReviewRunner.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        status.id(checks)
    }

    @ViewBuilder private var status: some View {
        switch store.reviewRunner {
        case .app:
            if !ClaudeApp.isInstalled {
                missing("The Claude app isn't installed.", link: "Download", "https://claude.ai/download")
            } else if let path = ClaudeCLI.executable?.path {
                CLISignInStatus(
                    path: (path as NSString).abbreviatingWithTildeInPath, ready: ready,
                    signedIn: { "Reviews run in the background with \($0). Click one when it's done to open it in the app." },
                    signedOut: "Sign in to the claude command so reviews run in the background. Until then, each opens as a draft you send.")
            } else {
                missing("Each review opens as a draft you send. Install Claude Code to run them in the background.",
                        link: "Install Claude Code", "https://docs.anthropic.com/en/docs/claude-code")
            }
        case .cli:
            if let path = ClaudeCLI.executable?.path {
                CLISignInStatus(
                    path: (path as NSString).abbreviatingWithTildeInPath, ready: ready,
                    signedIn: { "Runs in the background with \($0). Opening a review resumes it in Terminal." },
                    signedOut: "Claude Code isn't signed in.")
            } else {
                missing("The claude command isn't installed.", link: "Install Claude Code",
                        "https://docs.anthropic.com/en/docs/claude-code")
            }
        case .off:
            Text("No Clawd button on pull requests. You can turn this on later in Settings › Review.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func ready(_ text: String) -> some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.callout)
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.multicolor)
    }

    private func missing(_ text: String, link title: String, _ url: String) -> some View {
        HStack {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
            Spacer()
            Link(title, destination: URL(string: url)!)
            Button("Check Again") { checks += 1 }
        }
    }
}

/// The CLI has its own login, so it can be installed and still not able to run a review.
private struct CLISignInStatus<Ready: View>: View {
    let path: String
    let ready: (String) -> Ready
    let signedIn: (String) -> String
    let signedOut: String
    @State private var isSignedIn: Bool?
    @State private var checks = 0

    var body: some View {
        Group {
            switch isSignedIn {
            case true?:
                ready(signedIn(path))
            case false?:
                HStack {
                    Label(signedOut, systemImage: "exclamationmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Sign In…") { ClaudeCLI.signIn() }
                    Button("Check Again") { checks += 1 }
                }
            case nil:
                Label("Checking Claude Code's sign-in…", systemImage: "ellipsis.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: checks) { isSignedIn = await ClaudeCLI.isSignedIn() ?? true }
    }
}

/// The first message of a review session.
struct ReviewPromptField: View {
    @Bindable var store: ReviewStore

    var body: some View {
        TextField("First message", text: $store.reviewTemplate, prompt: Text(ReviewPrompt.defaultTemplate), axis: .vertical)
            .lineLimit(1...4)
    }
}

/// How many GitHub clones the review button can find in your folders.
struct ClonesFound: View {
    let roots: [String]
    @State private var count: Int?

    var body: some View {
        Group {
            switch count {
            case nil: Text("Looking for clones…")
            case 0: Text("No GitHub clones found here yet.").foregroundStyle(.orange)
            case 1: Text("Found 1 GitHub clone.")
            case let count?: Text("Found \(count) GitHub clones.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .task(id: roots) { count = await LocalRepos.clones(in: roots).count }
    }
}

enum CloneFolders {
    /// Asks for a folder and adds it to where reviews look for your clones.
    @MainActor static func add(to store: ReviewStore) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = (url.path as NSString).abbreviatingWithTildeInPath
        if !store.reviewRoots.contains(path) { store.reviewRoots.append(path) }
    }
}
