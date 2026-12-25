import AppKit
import SwiftUI

/// First-launch / post-logout welcome screen. Drives the QR-code login flow.
struct WelcomeView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var connection: AppConnection
    @State private var phase: LoginService.Phase = .starting
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "message.badge.filled.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)

            Text("Welcome to Parley")
                .font(.largeTitle.weight(.semibold))

            Text("Open WhatsApp on your phone, then scan the code below to link this Mac.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            qrPanel
                .frame(width: 240, height: 240)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))

            statusLine

            HStack {
                Button("Retry") { startLogin() }
                    .controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { startLogin() }
        .onDisappear {
            loginTask?.cancel()
            loginTask = nil
        }
    }

    @ViewBuilder
    private var qrPanel: some View {
        switch phase {
        case .qrCode(let png):
            if let image = NSImage(data: png) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            } else {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        case .starting, .waitingForQR:
            ProgressView("Waiting for QR…")
        case .success:
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 80))
                .foregroundStyle(.green)
        case .timeout:
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 60))
                .foregroundStyle(.orange)
        case .error:
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 60))
                .foregroundStyle(.red)
        case .disconnected:
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 50))
                .foregroundStyle(.secondary)
        }
    }

    private var statusLine: some View {
        Text(statusText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
    }

    private var statusText: String {
        switch phase {
        case .starting:       return "Starting login…"
        case .waitingForQR:   return "Waiting for QR code…"
        case .qrCode:         return "Scan the QR code with WhatsApp on your phone."
        case .success:        return "Connected. Loading your chats…"
        case .timeout:        return "Timed out. Tap Retry to start over."
        case .error(let msg): return msg
        case .disconnected:   return "Disconnected from backend."
        }
    }

    private func startLogin() {
        loginTask?.cancel()
        guard let socketGetter = currentSocketGetter() else {
            phase = .error("Backend not yet running")
            return
        }
        let service = LoginService(socketPath: socketGetter)
        loginTask = Task { @MainActor in
            for await newPhase in await service.run() {
                self.phase = newPhase
                if case .success = newPhase {
                    // The EventStream side will receive a fresh ChatList; the
                    // store's appPhase will flip to .ready and RootView will
                    // navigate away from this screen.
                    break
                }
            }
        }
    }

    /// Minor helper so the closure passed into `LoginService` does not capture
    /// the full `AppConnection`.
    private func currentSocketGetter() -> (@Sendable () async -> String?)? {
        // We don't expose `socketPath` directly, so re-resolve via the
        // supervisor. That's also the same source of truth the EventStream
        // uses, so the values stay in sync.
        return {
            try? await BackendSupervisor.shared.ensureRunning()
        }
    }
}
