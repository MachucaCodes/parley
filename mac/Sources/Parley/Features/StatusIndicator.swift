import SwiftUI

/// Backend connection dot + text label + Reconnect button. Sits in the
/// toolbar of the main window. Real WhatsApp connection / battery /
/// model-progress indicators get added in the `toasts_status` todo.
struct ConnectionIndicator: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var connection: AppConnection

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(label)
                .foregroundStyle(.secondary)
                .font(.caption)
            if case .reconnecting = store.connectionState {
                Button("Reconnect") { connection.reconnect() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            } else if case .disconnected = store.connectionState {
                Button("Reconnect") { connection.reconnect() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
        .help(tooltip)
    }

    private var dotColor: Color {
        switch store.connectionState {
        case .connected:    return .green
        case .connecting, .reconnecting:
            return .yellow
        case .disconnected: return .red
        }
    }

    private var label: String {
        switch store.connectionState {
        case .connected:    return "Connected"
        case .connecting:   return "Connecting…"
        case .reconnecting(let nextIn):
            return String(format: "Reconnecting in %.1fs", nextIn)
        case .disconnected: return "Disconnected"
        }
    }

    private var tooltip: String {
        switch store.connectionState {
        case .connected:    return "Backend stream healthy"
        case .connecting:   return "Opening EventStream…"
        case .reconnecting(let nextIn):
            return String(format: "Last attempt failed; retrying in %.1fs", nextIn)
        case .disconnected: return "Backend not reachable"
        }
    }
}
