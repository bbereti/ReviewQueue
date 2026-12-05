import SwiftUI

@main
struct ReviewQueueApp: App {
    // `open ReviewQueue.app --args -demo YES` shows fake data (see Makefile).
    @State private var store = ReviewStore(demo: UserDefaults.standard.bool(forKey: "demo"))
    @AppStorage("hasOnboarded") private var hasOnboarded = false

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(store: store)
        } label: {
            // Menu bar labels only render an Image and a Text, so no custom layout here.
            let count = store.badgeCount
            if store.errorMessage == nil {
                Image("pr-open")
            } else {
                Image(systemName: "exclamationmark.triangle")
            }
            if count > 0 { Text("\(count)") }
        }
        .menuBarExtraStyle(.window)

        Window("Welcome to ReviewQueue", id: "onboarding") {
            OnboardingView(store: store)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(hasOnboarded ? .suppressed : .presented)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView(store: store)
        }
    }
}
