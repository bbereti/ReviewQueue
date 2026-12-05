import AppKit
import SwiftUI

/// A menu-bar-only app never becomes active by itself, so its windows open behind
/// whatever you're using. While one of our windows is open, behave like a normal app
/// (Dock icon, ⌘-Tab, comes to the front), then go back to menu-bar-only.
@MainActor
enum DockPresence {
    private static var openWindows = 0

    static func windowAppeared() {
        openWindows += 1
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    static func windowDisappeared() {
        openWindows = max(0, openWindows - 1)
        if openWindows == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}

extension View {
    func keepsAppInDock() -> some View {
        onAppear(perform: DockPresence.windowAppeared)
            .onDisappear(perform: DockPresence.windowDisappeared)
    }
}
