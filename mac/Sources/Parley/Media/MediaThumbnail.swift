import AppKit
import AVFoundation
import AVKit
import QuickLookThumbnailing
import SwiftUI

/// Inline media preview that pulls bytes through `MediaService` and renders
/// them as an `NSImage`. Video previews add native in-app playback while
/// images retain the parent's QuickLook behavior.
struct MediaThumbnail: View {
    let messageID: String
    let kind: MessageKind
    let mimeHint: String
    /// Pixel size the sender reported, or zero. Sizes the placeholder like
    /// the finished picture so the thread doesn't jump when it loads.
    let pixelSize: CGSize

    @EnvironmentObject private var connection: AppConnection
    @State private var image: NSImage?
    @State private var failed: Bool = false
    @State private var loading: Bool = false
    @State private var videoURL: URL?
    @State private var videoDuration: String?
    @State private var playback: VideoPlayback?

    /// Media that failed to load recently (WhatsApp deletes old media from
    /// its servers). Reopening the chat shows the failure straight away
    /// instead of asking WhatsApp again each time.
    @MainActor private static var recentFailures: [String: Date] = [:]
    private static let failureMemory: TimeInterval = 10 * 60

    /// Video lengths already read, so reopening a chat doesn't decode the
    /// video again just to label it.
    @MainActor private static var videoDurations: [String: String] = [:]

    init(messageID: String, kind: MessageKind, mimeHint: String, pixelSize: CGSize = .zero) {
        self.messageID = messageID
        self.kind = kind
        self.mimeHint = mimeHint
        self.pixelSize = pixelSize
        // A preview decoded earlier draws in the bubble's first frame, with
        // no placeholder flash, when the chat is opened again.
        _image = State(initialValue: ThumbnailStore.shared.memoryImage(for: messageID))
        if let failedAt = Self.recentFailures[messageID],
           Date().timeIntervalSince(failedAt) < Self.failureMemory {
            _failed = State(initialValue: true)
        }
    }

    init(message: Message) {
        self.init(
            messageID: message.id,
            kind: message.kind,
            mimeHint: message.mimeType,
            pixelSize: CGSize(width: message.mediaWidth, height: message.mediaHeight)
        )
    }

    var body: some View {
        Group {
            if kind == .video {
                videoPreview
            } else {
                imagePreview
            }
        }
        .task { await loadIfNeeded() }
        .sheet(item: $playback) { playback in
            VideoPlayerSheet(messageID: messageID, url: playback.url)
        }
    }

    @ViewBuilder
    private var imagePreview: some View {
        if let image {
            renderedImage(image)
        } else if failed {
            placeholder(systemName: "exclamationmark.triangle", text: "Failed to load")
        } else if loading {
            placeholder(systemName: "hourglass", text: "Loading…")
        } else {
            placeholder(systemName: kind == .document ? "doc.richtext" : "photo", text: "Tap to load")
                .onTapGesture { Task { await load() } }
        }
    }

    private var videoPreview: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: videoPreviewSize.width, height: videoPreviewSize.height)
            } else if failed {
                placeholder(systemName: "exclamationmark.triangle", text: "Failed to load")
                    .onTapGesture { Task { await load() } }
            } else if loading {
                placeholder(systemName: "video", text: "Loading video…")
            } else {
                placeholder(systemName: "video", text: "Tap to load")
                    .onTapGesture { Task { await load() } }
            }

            if let videoURL {
                Button {
                    let token = Diagnostics.shared.token(for: messageID)
                    Diagnostics.shared.info("video-playback", "player requested message=\(token)")
                    playback = VideoPlayback(url: videoURL)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.78))
                        .frame(width: 52, height: 52)
                        .background(.white.opacity(0.88), in: Circle())
                        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .help("Play video")
                .accessibilityLabel("Play video")
            }

            if let videoDuration {
                VStack {
                    Spacer()
                    HStack {
                        Label(videoDuration, systemImage: "video.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.58), in: Capsule())
                        Spacer()
                    }
                    .padding(8)
                }
            }
        }
        .frame(width: videoPreviewSize.width, height: videoPreviewSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var videoPreviewSize: CGSize {
        if let image, image.size.width >= 1, image.size.height >= 1 {
            return Self.previewSize(for: image.size)
        }
        return Self.previewSize(for: pixelSize)
    }

    /// WhatsApp draws stickers at a fixed ~190pt box with no bubble.
    nonisolated static let stickerSide: CGFloat = 190

    @ViewBuilder
    private func renderedImage(_ image: NSImage) -> some View {
        if kind == .sticker {
            let size = Self.previewSize(for: image.size, maxWidth: Self.stickerSide, maxHeight: Self.stickerSide)
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
        } else if kind == .document {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 340, height: 160, alignment: .top)
                .clipped()
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            let size = Self.previewSize(for: image.size)
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                // Native WhatsApp draws media much larger — roughly a
                // 340pt column with tall portraits allowed to run ~420pt.
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    nonisolated static func previewSize(
        for imageSize: CGSize,
        maxWidth: CGFloat = 340,
        maxHeight: CGFloat = 420
    ) -> CGSize {
        guard imageSize.width >= 1, imageSize.height >= 1 else {
            return CGSize(width: maxWidth, height: 255)
        }
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func placeholder(systemName: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemName).font(.title2)
            Text(text).font(.caption)
        }
        .foregroundStyle(.secondary)
        // Match the loaded image's footprint as closely as possible so the
        // thread doesn't reflow (and yank the scroll position) when
        // thumbnails finish loading.
        .frame(width: placeholderSize.width, height: placeholderSize.height)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var placeholderSize: CGSize {
        switch kind {
        case .sticker:
            return Self.previewSize(for: pixelSize, maxWidth: Self.stickerSide, maxHeight: Self.stickerSide)
        case .document:
            return CGSize(width: 340, height: 160)
        default:
            return Self.previewSize(for: pixelSize)
        }
    }

    /// Fetch eagerly for visual media, including a PDF's first-page preview.
    /// A preview cached on disk is shown first; videos still fetch their file
    /// afterwards so the play button works.
    private func loadIfNeeded() async {
        guard !failed else { return }
        guard kind == .image || kind == .video || kind == .document || kind == .sticker else { return }
        if image == nil, let cached = await ThumbnailStore.shared.cachedImage(for: messageID) {
            image = cached
        }
        if image == nil || (kind == .video && videoURL == nil) {
            await load()
        }
    }

    private func load() async {
        guard let service = connection.mediaService else { return }
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            if kind == .video {
                let blob = try await service.media(for: messageID)
                // Full-size WhatsApp media eventually expires, but its saved
                // message can still contain a JPEG poster. Render that poster
                // without a play button when the backend returns it.
                if blob.mimeType.hasPrefix("image/") {
                    await render(blob: blob)
                    videoURL = nil
                    videoDuration = nil
                    return
                }
                let url = try await service.localFile(
                    for: messageID,
                    preferredMimeType: mimeHint
                )
                if image != nil, let duration = Self.videoDurations[messageID] {
                    videoURL = url
                    videoDuration = duration
                    return
                }
                let metadata = await videoMetadata(from: url)
                if let duration = metadata.duration {
                    Self.videoDurations[messageID] = duration
                }
                videoURL = url
                image = metadata.image ?? image
                videoDuration = metadata.duration
            } else {
                let blob = try await service.media(for: messageID)
                await render(blob: blob)
            }
        } catch {
            Diagnostics.shared.error("media-render", "media preview failed message=\(Diagnostics.shared.token(for: messageID)) error=\(String(describing: error))")
            failed = true
        }
        if failed {
            Self.recentFailures[messageID] = Date()
        }
    }

    @MainActor
    private func render(blob: MediaService.Blob) async {
        // Decoding and shrinking happen off the main thread; the result is
        // cached so the next visit draws it immediately.
        image = await ThumbnailStore.shared.makeImage(from: blob, messageID: messageID, kind: kind)
        // A zero-sized image feeds scaledToFit a NaN aspect ratio, which
        // poisons the whole window's layout — treat it as a failed load.
        if let img = image, img.size.width < 1 || img.size.height < 1 {
            image = nil
        }
        if image == nil { failed = true }
    }

    /// Decode both presentation metadata and a poster from the same local URL
    /// that the player will use.
    private func videoMetadata(from url: URL) async -> VideoMetadata {
        let started = ContinuousClock.now
        let token = Diagnostics.shared.token(for: messageID)
        Diagnostics.shared.info("media-render", "video metadata started message=\(token)")
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 600, height: 600)
            let cg = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
            Diagnostics.shared.info("media-render", "video metadata completed message=\(token) duration_ms=\(Self.milliseconds(since: started)) video_seconds=\(Int(duration.seconds.rounded()))")
            return VideoMetadata(
                image: ThumbnailStore.shared.store(cg, for: messageID),
                duration: Self.format(duration: duration)
            )
        } catch {
            // Poster extraction is cosmetic. The URL is still retained so a
            // format understood by AVPlayer can be opened and report its own
            // playback error rather than hiding the play action entirely.
            Diagnostics.shared.error("media-render", "video metadata failed message=\(token) duration_ms=\(Self.milliseconds(since: started)) error=\(error.localizedDescription)")
            return VideoMetadata(image: nil, duration: nil)
        }
    }

    private static func format(duration: CMTime) -> String? {
        let seconds = duration.seconds
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let remainder = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}

private struct VideoMetadata {
    let image: NSImage?
    let duration: String?
}

private struct VideoPlayback: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct VideoPlayerSheet: View {
    let messageID: String
    let url: URL

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(messageID: String, url: URL) {
        self.messageID = messageID
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Video")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)

            Divider()

            NativeVideoPlayer(player: player)
                .frame(minWidth: 640, minHeight: 400)
                .background(.black)
        }
        .onAppear {
            Diagnostics.shared.info("video-playback", "player opened message=\(Diagnostics.shared.token(for: messageID))")
            player.play()
        }
        .onDisappear {
            player.pause()
            Diagnostics.shared.info("video-playback", "player closed message=\(Diagnostics.shared.token(for: messageID))")
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .AVPlayerItemFailedToPlayToEndTime,
            object: player.currentItem
        )) { notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Diagnostics.shared.error("video-playback", "playback failed message=\(Diagnostics.shared.token(for: messageID)) error=\(error?.localizedDescription ?? "unknown")")
        }
    }
}

/// `SwiftUI.VideoPlayer` aborts while instantiating its private bridge with
/// the Swift 6.3/macOS 26 runtime used by this app. Hosting AVKit's AppKit view
/// directly gives us the same native controls without that fragile layer.
private struct NativeVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
