import SwiftUI

/// Compact "Phone offline · last seen X" + battery indicator. Mirrors the
/// status line in the Rust TUI (`tui/src/ui/header.rs`). Only renders content
/// when we actually have a `StatusUpdate`.
struct PhoneStatusIndicator: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        if shouldShow {
            HStack(spacing: 8) {
                phoneSection
                // WhatsApp multi-device stopped reporting battery for most
                // phones — 0 with no charging flag means "unknown", not
                // "empty", so draw nothing rather than a scary empty pill.
                if store.status.batteryCharge > 0 || store.status.batteryLoading {
                    batteryIcon
                }
            }
        }
    }

    private var shouldShow: Bool {
        store.status.connected || !store.status.lastSeen.isEmpty
    }

    @ViewBuilder
    private var phoneSection: some View {
        if store.status.connected {
            Label("Phone online", systemImage: "iphone")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
                .help("Phone online")
        } else {
            HStack(spacing: 4) {
                Image(systemName: "iphone.slash")
                    .foregroundStyle(.orange)
                Text("Phone offline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !store.status.lastSeen.isEmpty {
                    Text("· \(store.status.lastSeen)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .help("Phone is not reachable")
        }
    }

    private var batteryIcon: some View {
        Image(systemName: batterySymbol)
            .foregroundStyle(batteryTint)
            .help(batteryTooltip)
    }

    private var batterySymbol: String {
        let charge = store.status.batteryCharge
        if store.status.batteryLoading { return "battery.100.bolt" }
        if store.status.batteryPowersave { return "bolt.slash" }
        switch charge {
        case ..<10:  return "battery.0"
        case ..<35:  return "battery.25"
        case ..<65:  return "battery.50"
        case ..<85:  return "battery.75"
        default:     return "battery.100"
        }
    }

    private var batteryTint: Color {
        if store.status.batteryLoading { return .green }
        if store.status.batteryCharge < 15 { return .red }
        return .secondary
    }

    private var batteryTooltip: String {
        var parts: [String] = []
        if store.status.batteryCharge > 0 { parts.append("\(store.status.batteryCharge)%") }
        if store.status.batteryLoading    { parts.append("charging") }
        if store.status.batteryPowersave  { parts.append("low-power mode") }
        return parts.isEmpty ? "Battery unknown" : parts.joined(separator: " · ")
    }
}

/// Small inline progress bar for `ModelProgress`. Hidden until the backend
/// reports an in-flight download. PRD §4.6.
struct ModelProgressIndicator: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        if let dl = store.modelProgress, dl.totalBytes > 0 {
            HStack(spacing: 6) {
                ProgressView(value: Double(dl.downloadedBytes), total: Double(dl.totalBytes))
                    .frame(width: 80)
                Text(dl.modelName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .help("Downloading \(dl.modelName) (\(dl.downloadedBytes)/\(dl.totalBytes) bytes)")
        }
    }
}
