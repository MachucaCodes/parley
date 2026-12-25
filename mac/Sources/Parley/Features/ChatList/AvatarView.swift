import AppKit
import SwiftUI

/// Circular chat avatar: the real WhatsApp profile picture when available,
/// otherwise the palette-tinted initials circle used since v1. Loads lazily
/// through `AvatarService`, which caches both hits and misses.
struct AvatarView: View {
    let chatID: String
    let name: String
    let palette: [String]
    /// Whether WhatsApp is connected. Passed in rather than read from the
    /// store so avatars don't redraw on every store change.
    let connected: Bool
    var size: CGFloat = 36

    @EnvironmentObject private var connection: AppConnection
    @State private var image: NSImage?
    @State private var imageChatID: String?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                initialsFallback
            }
        }
        .frame(width: size, height: size)
        // Reload when WhatsApp (re)connects: fetches made before the backend
        // was connected fail, and nothing else would ask again.
        .task(id: LoadKey(chatID: chatID, connected: connected)) { await load() }
    }

    private var initialsFallback: some View {
        ZStack {
            Circle().fill(ColorPalette.color(forID: chatID, palette: palette).opacity(0.25))
            Text(initials)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(ColorPalette.color(forID: chatID, palette: palette))
        }
    }

    private var initials: String {
        let words = name.split(separator: " ").prefix(2)
        return words.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    private struct LoadKey: Hashable {
        let chatID: String
        let connected: Bool
    }

    private func load() async {
        // Keep a loaded photo across reconnects; clear it only when the row
        // now shows a different chat.
        if imageChatID != chatID {
            image = nil
            imageChatID = nil
        }
        if image != nil { return }
        // The sidebar renders from the launch-hint cache before the
        // connection (and its services) exist — wait for the service rather
        // than silently giving up, or launch-time rows never get photos.
        var service = connection.avatarService
        var waited: Double = 0
        while service == nil, waited < 10, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 0.25
            service = connection.avatarService
        }
        guard let service, !Task.isCancelled else { return }
        guard let data = await service.avatar(for: chatID),
              let img = NSImage(data: data),
              img.size.width >= 1, img.size.height >= 1
        else { return }
        image = img
        imageChatID = chatID
    }
}
