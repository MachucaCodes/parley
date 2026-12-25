import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bottom-of-thread composer. Holds a growing text field, a paperclip button
/// for `NSOpenPanel`, supports drag-and-drop of files, paste-image, and
/// optimistic local append on send. Promotes the chat selection to COMMIT on
/// focus / send so the backend marks the chat read. PRD §4.5.
struct ComposerView: View {
    let chat: Chat
    @EnvironmentObject private var store: AppStore
    @Environment(\.interfaceZoomScale) private var zoomScale
    @State private var text: String = ""
    @State private var measuredHeight: CGFloat = 0
    @State private var pastedImage: NSImage?
    @State private var isPreparingPastedImage = false
    @State private var emojiPickerPresented = false
    @State private var pendingTextInsertion: ComposerTextInsertion?
    @StateObject private var voiceRecorder = VoiceMessageRecorder()
    @FocusState private var composerFocused: Bool

    /// One line when empty, grows with the text, caps at ~6 lines after which
    /// the inner text view scrolls.
    private var composerHeight: CGFloat {
        min(max(measuredHeight, 28 * zoomScale), 120 * zoomScale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pastedImage {
                pastedImagePreview(pastedImage)
            }

            if voiceRecorder.isActive {
                voiceRecordingControls
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    attachButton
                    pasteImageButton
                    emojiButton
                    ComposerTextView(
                        text: $text,
                        measuredHeight: $measuredHeight,
                        onSubmit: send,
                        onPasteImage: handlePastedImage,
                        focusToken: store.composerFocusToken,
                        pendingInsertion: pendingTextInsertion,
                        // Esc hops back to chat search — closing the loop:
                        // ⌘L → type name → Enter → type message → Esc → next name.
                        onEscape: { store.searchFocusToken += 1 }
                    )
                    .frame(height: composerHeight)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .focused($composerFocused)
                    .animation(.easeOut(duration: 0.1), value: composerHeight)

                    if hasComposedContent {
                        sendButton
                    } else {
                        microphoneButton
                    }
                }
            }
        }
        .padding(10)
        .onChange(of: composerFocused) { _, focused in
            if focused { store.commitCurrentChat() }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
        .onChange(of: chat.id) { _, _ in
            cancelVoiceRecording(reason: "chat changed")
        }
        .onDisappear {
            cancelVoiceRecording(reason: "composer disappeared")
        }
    }

    private var emojiButton: some View {
        Button {
            emojiPickerPresented.toggle()
            Diagnostics.shared.debug(
                "emoji-picker",
                "picker \(emojiPickerPresented ? "opened" : "closed") chat=\(Diagnostics.shared.token(for: chat.id))"
            )
        } label: {
            Image(systemName: "face.smiling")
                .font(.title3)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help("Choose an emoji")
        .accessibilityLabel("Choose an emoji")
        .popover(isPresented: $emojiPickerPresented, arrowEdge: .top) {
            emojiPicker
        }
    }

    private var emojiPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Emoji")
                .font(.headline)
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(30), spacing: 5), count: 8),
                spacing: 5
            ) {
                ForEach(Self.commonEmoji, id: \.self) { emoji in
                    Button(emoji) {
                        insertEmoji(emoji)
                    }
                    .buttonStyle(.plain)
                    .font(.title2)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Insert \(emoji)")
                }
            }
            Divider()
            Button("More Emoji…") {
                emojiPickerPresented = false
                focusComposer()
                DispatchQueue.main.async {
                    NSApp.orderFrontCharacterPalette(nil)
                }
            }
            .buttonStyle(.link)
        }
        .padding(12)
    }

    private func insertEmoji(_ emoji: String) {
        pendingTextInsertion = ComposerTextInsertion(text: emoji)
        Diagnostics.shared.debug("emoji-picker", "emoji inserted")
        focusComposer()
    }

    private func focusComposer() {
        store.composerFocusToken += 1
    }

    private static let commonEmoji = [
        "😀", "😃", "😄", "😁", "😂", "🥹", "😊", "😍",
        "😘", "😎", "🤔", "🙄", "😢", "😭", "😡", "🥳",
        "👍", "👎", "👏", "🙌", "🙏", "🤝", "💪", "👋",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍",
        "🔥", "✨", "🎉", "✅", "💯", "👀", "🤣", "🤗",
    ]

    private var pasteImageButton: some View {
        Button {
            tryPasteImageFromClipboard()
        } label: {
            Image(systemName: "doc.on.clipboard")
                .font(.title3)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help("Paste image from clipboard")
    }

    private func tryPasteImageFromClipboard() {
        let pb = NSPasteboard.general
        guard let image = ComposerPasteTextView.image(from: pb) else {
            store.toasts.append(.init(severity: .info, text: "No image on clipboard"))
            return
        }
        handlePastedImage(image)
    }

    private var attachButton: some View {
        Button {
            attachFromPanel()
        } label: {
            Image(systemName: "paperclip")
                .font(.title3)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help("Attach a file")
    }

    private var sendButton: some View {
        Button {
            send()
        } label: {
            Image(systemName: "arrow.up.circle.fill")
                .font(.title)
                .foregroundStyle(!canSend
                    ? AnyShapeStyle(.tertiary)
                    : AnyShapeStyle(.tint))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSend)
    }

    private var microphoneButton: some View {
        Button {
            beginVoiceRecording()
        } label: {
            Image(systemName: "mic.fill")
                .font(.title2)
                .foregroundStyle(AnyShapeStyle(.tint))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .help("Record a voice message")
        .accessibilityLabel("Record a voice message")
    }

    private var voiceRecordingControls: some View {
        HStack(spacing: 12) {
            Button {
                cancelVoiceRecording(reason: "user cancelled")
            } label: {
                Image(systemName: "trash")
                    .font(.title3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("Cancel voice message")
            .accessibilityLabel("Cancel voice message")

            HStack(spacing: 8) {
                if voiceRecorder.phase == .requestingPermission {
                    ProgressView()
                        .controlSize(.small)
                    Text("Requesting microphone access…")
                } else {
                    Circle()
                        .fill(.red)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    Text(VoiceMessageRecorder.formattedDuration(voiceRecorder.duration))
                        .monospacedDigit()
                    Text("Recording voice message")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 10)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            Button {
                finishAndSendVoiceRecording()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
                    .foregroundStyle(voiceRecorder.isRecording
                        ? AnyShapeStyle(.tint)
                        : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)
            .disabled(!voiceRecorder.isRecording)
            .help("Send voice message")
            .accessibilityLabel("Send voice message")
        }
    }

    private var hasComposedContent: Bool {
        pastedImage != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSend: Bool {
        !isPreparingPastedImage && (
            pastedImage != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    private func pastedImagePreview(_ image: NSImage) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Pasted image")
                    .font(.callout.weight(.semibold))
                Text(isPreparingPastedImage ? "Preparing…" : "Ready to send")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isPreparingPastedImage {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    pastedImage = nil
                    Diagnostics.shared.info(
                        "composer-paste",
                        "pending image removed chat=\(Diagnostics.shared.token(for: chat.id))"
                    )
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove pasted image")
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPreparingPastedImage ? "Preparing pasted image" : "Pasted image ready to send")
    }

    // MARK: - Actions

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pastedImage {
            guard !isPreparingPastedImage else { return }
            prepareAndSend(pastedImage, accompanyingText: trimmed)
        } else if !trimmed.isEmpty {
            store.sendText(chat.id, trimmed)
            text = ""
        }
    }

    private func attachFromPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            store.sendMedia(chat.id, fileURL: url)
        }
    }

    private func beginVoiceRecording() {
        let chatToken = Diagnostics.shared.token(for: chat.id)
        Diagnostics.shared.info("voice-recording", "start requested chat=\(chatToken)")
        Task {
            do {
                try await voiceRecorder.start()
                Diagnostics.shared.info("voice-recording", "start completed chat=\(chatToken)")
            } catch VoiceMessageRecorder.RecorderError.cancelled {
                // The user navigated away or cancelled while the system
                // permission sheet was open.
            } catch {
                Diagnostics.shared.error(
                    "voice-recording",
                    "start failed chat=\(chatToken) error=\(error.localizedDescription)"
                )
                store.toasts.append(.init(severity: .error, text: error.localizedDescription))
            }
        }
    }

    private func finishAndSendVoiceRecording() {
        let chatToken = Diagnostics.shared.token(for: chat.id)
        do {
            let recording = try voiceRecorder.finish()
            Diagnostics.shared.info(
                "voice-recording",
                "send requested chat=\(chatToken) duration_ms=\(Int(recording.duration * 1_000)) bytes=\(recording.bytes)"
            )
            store.sendMedia(chat.id, fileURL: recording.url)
        } catch {
            Diagnostics.shared.warning(
                "voice-recording",
                "send skipped chat=\(chatToken) error=\(error.localizedDescription)"
            )
            store.toasts.append(.init(severity: .info, text: error.localizedDescription))
        }
    }

    private func cancelVoiceRecording(reason: String) {
        guard voiceRecorder.isActive else { return }
        Diagnostics.shared.info(
            "voice-recording",
            "cancel requested chat=\(Diagnostics.shared.token(for: chat.id)) reason=\(reason)"
        )
        voiceRecorder.cancel()
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
            guard
                let data = item as? Data,
                let url = URL(dataRepresentation: data, relativeTo: nil)
            else { return }
            Task { @MainActor in
                store.sendMedia(chat.id, fileURL: url)
            }
        }
        return true
    }

    private func handlePastedImage(_ image: NSImage) {
        pastedImage = image
        Diagnostics.shared.info(
            "composer-paste",
            "image staged chat=\(Diagnostics.shared.token(for: chat.id)) size=\(Int(image.size.width))x\(Int(image.size.height))"
        )
    }

    private func prepareAndSend(_ image: NSImage, accompanyingText: String) {
        let started = ContinuousClock.now
        guard let tiff = image.tiffRepresentation,
              !tiff.isEmpty else {
            Diagnostics.shared.error(
                "composer-paste",
                "image conversion failed chat=\(Diagnostics.shared.token(for: chat.id))"
            )
            store.toasts.append(.init(severity: .error, text: "Could not read the pasted image"))
            return
        }

        isPreparingPastedImage = true
        if !accompanyingText.isEmpty { text = "" }
        Task {
            do {
                let prepared = try await Self.preparePNG(tiff)
                isPreparingPastedImage = false
                pastedImage = nil
                Diagnostics.shared.info(
                    "composer-paste",
                    "image prepared chat=\(Diagnostics.shared.token(for: chat.id)) bytes=\(prepared.bytes) duration_ms=\(Self.milliseconds(since: started))"
                )
                // Clipboard images must use WhatsApp's image message path.
                // Declare this explicitly instead of relying on the temporary
                // filename extension to survive future encoder changes.
                store.sendMedia(chat.id, fileURL: prepared.url, as: .image)
                if !accompanyingText.isEmpty {
                    store.sendText(chat.id, accompanyingText)
                }
            } catch {
                isPreparingPastedImage = false
                if text.isEmpty, !accompanyingText.isEmpty { text = accompanyingText }
                Diagnostics.shared.error(
                    "composer-paste",
                    "image preparation failed chat=\(Diagnostics.shared.token(for: chat.id)) duration_ms=\(Self.milliseconds(since: started)) error=\(error.localizedDescription)"
                )
                store.toasts.append(.init(severity: .error, text: "Could not paste image: \(error.localizedDescription)"))
            }
        }
    }

    private nonisolated static func preparePNG(_ tiff: Data) async throws -> (url: URL, bytes: Int) {
        try await Task.detached(priority: .userInitiated) {
            guard let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                throw PastedImageError.conversionFailed
            }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("parley-paste-\(UUID().uuidString)")
                .appendingPathExtension("png")
            do {
                try png.write(to: tmp)
                return (tmp, png.count)
            } catch {
                throw error
            }
        }.value
    }

    private enum PastedImageError: LocalizedError {
        case conversionFailed

        var errorDescription: String? {
            switch self {
            case .conversionFailed:
                return "The clipboard image could not be converted to PNG."
            }
        }
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}
