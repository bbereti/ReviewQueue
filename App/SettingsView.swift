import SwiftUI

struct SettingsView: View {
    let store: ReviewStore

    var body: some View {
        TabView {
            GeneralSettings(store: store)
                .tabItem { Label("General", systemImage: "gearshape") }
            NotificationSettings(store: store)
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
            AccountSettings(store: store)
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
        }
        .frame(width: 480)
        .keepsAppInDock()
    }
}

struct GeneralSettings: View {
    let store: ReviewStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            LaunchAtLoginToggle()
            TeamRequestsToggle(store: store)
            LabeledContent("Welcome screen") {
                Button("Show Again") { openWindow(id: "onboarding") }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct NotificationSettings: View {
    @Bindable var store: ReviewStore

    var body: some View {
        Form {
            NotificationPermissionRow(store: store)
            Section {
                Toggle(isOn: $store.notifyNewRequests) {
                    Text("Someone requests my review")
                    Text("As soon as the request shows up, usually within 2 minutes.")
                }
                ReminderPicker(store: store, title: "A review has been waiting")
                Toggle(isOn: $store.notifySnoozeEnded) {
                    Text("A snoozed review is back")
                    Text("When the snooze you picked runs out.")
                }
            } header: {
                Text("Notify me when")
            } footer: {
                Text("Drafts never notify, and snoozed reviews stay quiet until they're back. Team requests only notify when they count in the badge (General tab).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct AccountSettings: View {
    let store: ReviewStore

    var body: some View {
        Form {
            Section {
                GitHubConnection(store: store)
            } footer: {
                Text("Uses your GitHub CLI login (gh auth login) when there's one. A saved token is kept in your Keychain and needs the repo scope.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
