import SwiftUI

@main
struct ParleyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()
    @StateObject private var connection = AppConnection()
    @StateObject private var interfaceZoom = InterfaceZoomController()
    @AppStorage(SettingsKeys.appearance) private var appearance: String = "system"

    /// Settings → Appearance. `nil` follows the system (PRD §4.9).
    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark":  return .dark
        default:      return nil
        }
    }

    var body: some Scene {
        WindowGroup("Parley") {
            RootView()
                .environmentObject(store)
                .environmentObject(connection)
                .environment(\.interfaceZoomScale, interfaceZoom.scale)
                .font(AppTypography.font(size: 14, scale: interfaceZoom.scale))
                // Explicit ideal size: without it SwiftUI derives the window's
                // ideal from content, and one long unbreakable message line
                // (URL, code string) balloons the window to thousands of
                // points on every chat switch.
                .frame(
                    minWidth: 900, idealWidth: 1100, maxWidth: .infinity,
                    minHeight: 600, idealHeight: 760, maxHeight: .infinity
                )
                .preferredColorScheme(preferredScheme)
                .task {
                    Diagnostics.shared.start()
                    NotificationCenterAdapter.shared.requestAuthorizationIfNeeded()
                    await connection.start(store: store)
                }
                .onDisappear { Task { await connection.stop() } }
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .commands {
            ParleyCommands(store: store, connection: connection, interfaceZoom: interfaceZoom)
        }

        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(connection)
                .environment(\.interfaceZoomScale, interfaceZoom.scale)
                .font(AppTypography.font(size: 14, scale: interfaceZoom.scale))
                .preferredColorScheme(preferredScheme)
        }

        Window("Keyboard Shortcuts", id: "help") {
            HelpView()
                .environment(\.interfaceZoomScale, interfaceZoom.scale)
                .font(AppTypography.font(size: 14, scale: interfaceZoom.scale))
                .preferredColorScheme(preferredScheme)
        }
        .windowResizability(.contentSize)
    }
}
