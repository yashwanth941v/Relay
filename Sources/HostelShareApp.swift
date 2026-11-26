import SwiftUI
import AppKit
import ServiceManagement

@main
struct HostelShareApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            SharePanel(controller: delegate.controller)
        } label: {
            MenuBarLabel(state: delegate.controller.state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Shares are owned by the app process: quitting must stop sharing. The
/// session is announced on launch and retracted on terminate.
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
        true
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
