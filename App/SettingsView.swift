import ReviewCore
import SwiftUI

struct SettingsView: View {
    let store: ReviewStore

    var body: some View {
        TabView {
            GeneralSettings(store: store)
                .tabItem { Label("General", systemImage: "gearshape") }
            ReviewSettings(store: store)
                .tabItem { Label("Review", systemImage: "sparkles") }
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
            HideOldRequestsPicker(store: store)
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
                Toggle(isOn: $store.notifyReviewFinished) {
                    Text("A Claude review finishes")
                    Text("With its score. Clicking it opens the session.")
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

/// The review button on a row: which prompt it sends, and where your clones are.
struct ReviewSettings: View {
    @Bindable var store: ReviewStore

    var body: some View {
        Form {
            Section {
                ReviewRunnerPicker(store: store)
            }

            if store.reviewRunner != .off {
                Section {
                    Picker("Reviews per PR", selection: $store.reviewsPerPR) {
                        ForEach(1...ReviewRun.maxThreads, id: \.self) { Text(verbatim: "\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("Each one is a full, separate review in its own checkout and Claude session. The badge shows the lowest score, and marks it ≠ when they disagree. ⌃-click Clawd to pick a different number for one PR.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ReviewPromptField(store: store)
                        .labelsHidden()
                    if store.reviewTemplate != ReviewPrompt.defaultTemplate {
                        Button("Use the Default") { store.reviewTemplate = ReviewPrompt.defaultTemplate }
                    }
                } header: {
                    Text("First message of the review")
                } footer: {
                    Text("{url}, {number}, {repo} and {title} are filled in from the PR. Name a skill in it, like the default does. Slash commands only work in background reviews.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach(store.reviewRoots, id: \.self) { root in
                        HStack {
                            Label(root, systemImage: "folder")
                            Spacer()
                            Button {
                                store.reviewRoots.removeAll { $0 == root }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove")
                        }
                    }
                    Button("Add Folder…") { CloneFolders.add(to: store) }
                } header: {
                    Text("Where your clones are")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        ClonesFound(roots: store.reviewRoots)
                        Text("Looks two levels deep for a clone of the PR's repository, then checks the PR out in its own worktree in ~/.reviewqueue/worktrees, so your working copy is never touched.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.snappy, value: store.reviewRunner)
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
