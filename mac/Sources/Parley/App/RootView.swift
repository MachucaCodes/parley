import SwiftUI

/// Top-level shell. Switches between the Welcome/QR view and the main three-pane
/// layout based on whether the user appears to be logged in.
struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var connection: AppConnection

    var body: some View {
        Group {
            switch store.appPhase {
            case .launching:
                LaunchingView()
            case .welcome:
                WelcomeView()
            case .ready:
                MainSplitView()
            }
        }
        .overlay(alignment: .topTrailing) { ToastOverlay() }
        .confirmationDialog(
            "Log out and unlink this Mac?",
            isPresented: $store.requestLogoutConfirmation
        ) {
            Button("Log Out", role: .destructive) { store.logout() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct LaunchingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Connecting to backend…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
