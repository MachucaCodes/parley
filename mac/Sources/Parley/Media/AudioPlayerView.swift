import AVFoundation
import SwiftUI

/// A minimal in-bubble audio player. Pulls bytes via `MediaService` on first
/// play, then drives `AVAudioPlayer` for playback. PRD §4.7 — voice notes
/// should play in-process, not by handing the file to QuickTime.
struct AudioPlayerView: View {
    let messageID: String

    @EnvironmentObject private var connection: AppConnection
    @State private var player: AVAudioPlayer?
    @State private var isPlaying: Bool = false
    @State private var loading: Bool = false
    @State private var failed: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await togglePlay() }
            } label: {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(loading)

            VStack(alignment: .leading, spacing: 2) {
                Text("Voice message").font(.caption.weight(.medium))
                Text(statusText).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var icon: String {
        if failed { return "exclamationmark.triangle" }
        if loading { return "hourglass" }
        return isPlaying ? "pause.circle.fill" : "play.circle.fill"
    }

    private var statusText: String {
        if failed { return "Failed to load" }
        if loading { return "Loading…" }
        if let player {
            return "\(Int(player.duration.rounded()))s"
        }
        return "Tap to play"
    }

    private func togglePlay() async {
        if let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
            } else {
                player.play()
                isPlaying = true
            }
            return
        }
        await load()
    }

    private func load() async {
        guard let service = connection.mediaService else { return }
        loading = true
        defer { loading = false }
        do {
            let blob = try await service.media(for: messageID)
            let p = try AVAudioPlayer(data: blob.data)
            p.prepareToPlay()
            self.player = p
            p.play()
            isPlaying = true
        } catch {
            failed = true
        }
    }
}
