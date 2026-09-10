import AppKit
import LaunchDeckCore
import SwiftUI

@main
struct LaunchDeckApp: App {
    @State private var model = AppModel()
    @State private var showsHosts = false
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("LaunchDeck", id: "main") {
            ContentView()
                .environment(model)
                .sheet(isPresented: $showsHosts) {
                    HostsSettingsView().environment(model)
                }
                .task { await model.refreshAll() }
                // A sibling task, never awaited by the one above: `sfltool dumpbtm` has been
                // measured writing nothing for 90 seconds, and the launchd list must not wait
                // behind it.
                .task { await model.refreshBackgroundItems() }
        }
        .defaultSize(width: 1180, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh") {
                    Task { await model.refresh() }
                }
                .keyboardShortcut("r")
                Button("Hosts…") { showsHosts = true }
            }
        }
    }
}

/// SwiftPM executables launch as background agents by default — without this the window
/// never comes forward and the app has no Dock presence.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Before activation, so the window never flashes the system appearance on the way up.
        Theme.applyAppAppearance()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
