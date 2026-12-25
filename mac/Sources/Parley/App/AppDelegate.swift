import AppKit
import SwiftUI

/// AppKit delegate hooked into the SwiftUI lifecycle. The only reason it
/// exists is the `applicationWillTerminate` hook so we can honour the
/// "Keep backend running on quit" preference. PRD §4.10.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftPM binaries have no Info.plist, so AppKit defaults their
        // activation policy to `.prohibited` — the window draws but the
        // process never appears in Cmd-Tab or the Dock. Force `.regular`
        // unconditionally; for proper `.app` bundles this is a no-op.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        let keep = UserDefaults.standard.object(forKey: SettingsKeys.keepBackendOnQuit) as? Bool ?? true
        if !keep {
            // Block briefly so the SIGTERM has time to be sent before the
            // process really exits. Worst case the OS reaps it for us.
            let sema = DispatchSemaphore(value: 0)
            Task {
                await BackendSupervisor.shared.killSpawnedBackend()
                sema.signal()
            }
            _ = sema.wait(timeout: .now() + 0.5)
        }
    }
}
