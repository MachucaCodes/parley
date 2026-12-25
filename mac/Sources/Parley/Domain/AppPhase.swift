import Foundation

/// Top-level phase the UI is in. Drives whether RootView shows the
/// LaunchingView, the Welcome/QR view, or the main split layout.
public enum AppPhase: Sendable, Equatable {
    /// Just started: connecting to the backend, no chat list yet.
    case launching
    /// Backend connected but WhatsApp session is not paired — show the QR flow.
    case welcome
    /// Backend connected and we have at least one ChatList — show the main UI.
    case ready
}
