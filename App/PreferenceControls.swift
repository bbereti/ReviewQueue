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
