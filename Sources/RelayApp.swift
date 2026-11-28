import SwiftUI
import AppKit
import ServiceManagement

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The controller decides whether the status item is inserted. Reading
        // the value here (rather than only inside the binding) is what makes
        // the scene re-evaluate when it changes.
        MenuBarExtra(isInserted: iconInserted(delegate.controller.isIconVisible)) {
            SharePanel(controller: delegate.controller)
        } label: {
            MenuBarLabel(state: delegate.controller.state)
        }
        .menuBarExtraStyle(.window)
    }

    /// Read-only: visibility is a consequence of state, not something the
    /// scene may set. Inserting a real item (rather than drawing an empty one)
    /// keeps the other menu bar items from leaving a gap where Relay was.
    private func iconInserted(_ visible: Bool) -> Binding<Bool> {
        Binding(get: { visible }, set: { _ in })
    }
}

/// Sharing is owned by the app process: quitting must stop it. The session is
/// announced on launch and retracted on terminate.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = ShareController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.beginSession()
        controller.startSampling()

        // Opening the app again should behave like opening it the first time,
        // so a previous Disconnect does not leave it silently inert.
        controller.resumeIfDisconnected()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.endSession()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // With the icon hidden there is nothing to click, so opening the app
        // again is the way back. Reveal before returning, otherwise the user
        // sees nothing happen.
        controller.revealIcon()
        return true
    }
}

/// Launch-at-login support via the supported modern API.
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Non-fatal: the app still works, the user just starts it manually.
        }
    }
}
