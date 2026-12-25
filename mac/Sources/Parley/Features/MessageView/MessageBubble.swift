import AppKit
import Foundation
import SwiftUI

/// A single chat-message bubble. Outgoing messages float right with a tinted
/// background, incoming messages float left in a neutral surface. The view is
/// purely presentational — it never reaches into the store except via the
/// `palette`/annotation parameters passed in by the parent. Mirrors the layout
/// rules in `tui/src/ui/message_view.rs:render_message_block`.
struct MessageBubble: View, Equatable {
    let message: Message
    let isGroup: Bool
    let palette: [String]
    let translation: String?
    let transcription: String?
    let savedPath: String?
    var onOpenAttachment: (() -> Void)? = nil
    /// `true` while a revoke we initiated is in flight (or done, until the
    /// next authoritative `ChatMessages` drops the message). Greys the bubble.
    var isRevoked: Bool = false
    @Environment(\.interfaceZoomScale) private var zoomScale
    /// Set by "Read more" on a long message.
    @State private var showFullText = false

    /// Message body size, matching native WhatsApp (~15pt vs the 13pt
    /// SwiftUI default). Annotations (translations, saved-path) stay smaller.
    static let bodyPointSize: CGFloat = 16

    /// Widest a bubble's text column gets, about 70 characters of body text
    /// per line, which is a comfortable reading measure.
    static let maxContentWidth: CGFloat = 560

    /// Opening a chat or any store change re-runs the thread's body; with
    /// this, SwiftUI redraws only the bubbles whose content changed. The
    /// attachment callback is left out: it always does the same thing for
    /// the same message.
    nonisolated static func == (lhs: MessageBubble, rhs: MessageBubble) -> Bool {
        lhs.message == rhs.message
            && lhs.isGroup == rhs.isGroup
            && lhs.palette == rhs.palette
            && lhs.translation == rhs.translation
            && lhs.transcription == rhs.transcription
            && lhs.savedPath == rhs.savedPath
            && lhs.isRevoked == rhs.isRevoked
    }

    var body: some View {
        HStack {
            if message.fromMe { Spacer(minLength: 60) }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                if message.forwarded {
                    forwardedBadge
                }
                if isGroup, !message.fromMe, !message.contactName.isEmpty {
                    if isSticker {
                        senderName
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Self.incomingBubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        senderName
                    }
                }

                if usesInlineTimestamp {
                    HStack(alignment: .lastTextBaseline, spacing: 8) {
                        contentBlock
                            .layoutPriority(1)
                        timestampLine
                            .fixedSize()
                    }
                } else {
                    contentBlock
                }

                if let transcription, !transcription.isEmpty {
                    derivedTextView(tag: "[TR]", transcription)
                }
                if let translation, !translation.isEmpty {
                    derivedTextView(tag: "(EN)", translation)
                }
                if let savedPath, !savedPath.isEmpty {
                    annotation(prefix: "💾", text: "saved to \(savedPath)")
                }

                if isRevoked {
                    Label("Deleted", systemImage: "trash")
                        .font(AppTypography.font(size: 11, scale: zoomScale))
                        .foregroundStyle(.secondary)
                }

                if isSticker {
                    // Stickers float without a bubble; WhatsApp gives the
                    // time its own small chip so it stays readable.
                    timestampLine
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Self.incomingBubble, in: Capsule())
                } else if !usesInlineTimestamp, message.kind != .poll {
                    timestampLine
                }
            }
            // Cap the bubble like WhatsApp does: on a wide window, long text,
            // transcripts and translations would otherwise run edge to edge
            // and become hard to read. Short messages still hug their text.
            .cappedWidth(Self.maxContentWidth * zoomScale)
            // Captionless image/video messages should hug the preview like
            // WhatsApp's media bubbles. MediaThumbnail supplies a concrete
            // aspect-fitted frame; avoid fixedSize here because nested ideal-
            // size queries can wedge SwiftUI's LazyVStack layout engine.
            .padding(.horizontal, isSticker ? 0 : (usesCompactMediaLayout ? 4 : 10))
            .padding(.vertical, isSticker ? 0 : (usesCompactMediaLayout ? 4 : 6))
            .background(isSticker ? Color.clear : bubbleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if message.isOptimistic {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .opacity(isRevoked ? 0.45 : 1)
            .overlay(alignment: message.fromMe ? .bottomTrailing : .bottomLeading) {
                if !reactionSummaries.isEmpty {
                    ReactionPillButton(message: message, palette: palette) { reactionBar }
                        .offset(
                            x: message.fromMe ? -Self.reactionHorizontalInset : Self.reactionHorizontalInset,
                            y: Self.reactionVerticalOffset
                        )
                }
            }
            .padding(.bottom, reactionSummaries.isEmpty ? 0 : Self.reactionVerticalOffset)

            if !message.fromMe { Spacer(minLength: 60) }
        }
    }
    // MARK: - Sub-views

    /// WhatsApp leaves only a small overlap between the bubble and reaction
    /// pill, then reserves the pill's hanging space in the message row.
    private static let reactionHorizontalInset: CGFloat = 10
    private static let reactionVerticalOffset: CGFloat = 20

    @ViewBuilder
    private var contentBlock: some View {
        switch message.kind {
        case .text:
            if !message.text.isEmpty {
                textBody
            } else {
                Text("(empty message)")
                    .font(bodyFont)
                    .italic()
                    .foregroundStyle(.secondary)
            }
        case .image:
            if message.isOptimistic {
                attachmentCard(icon: "photo", label: message.fileName.isEmpty ? "Image" : message.fileName)
            } else {
                MediaThumbnail(message: message)
            }
            caption
        case .video:
            if message.isOptimistic {
                attachmentCard(icon: "video", label: message.fileName.isEmpty ? "Video" : message.fileName)
            } else {
                MediaThumbnail(message: message)
            }
            caption
        case .audio:
            if message.isOptimistic {
                attachmentCard(icon: "waveform", label: message.fileName.isEmpty ? "Voice message" : message.fileName)
            } else {
                AudioPlayerView(messageID: message.id)
            }
        case .document:
            documentCard
            documentCaption
        case .sticker:
            if message.isOptimistic {
                attachmentCard(icon: "note", label: "Sticker")
            } else {
                MediaThumbnail(message: message)
            }
        case .poll:
            pollCard
        case .unknown:
            Text(message.text.isEmpty ? "(unsupported message)" : message.text)
                .italic()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    /// Message text. Long messages open collapsed behind "Read more", as in
    /// WhatsApp: besides being easier to scan, laying out several thousand
    /// characters is slow enough to delay opening the chat.
    @ViewBuilder
    private var textBody: some View {
        let collapsed = showFullText ? nil : Self.collapsedText(message.text)
        if let collapsed {
            VStack(alignment: .leading, spacing: 4) {
                Text(Linkify.attributed(collapsed))
                    .font(bodyFont)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                Button("Read more") { showFullText = true }
                    .buttonStyle(.link)
                    .font(AppTypography.font(size: 14, scale: zoomScale, weight: .medium))
            }
        } else {
            Text(Linkify.attributed(message.text))
                .font(bodyFont)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    /// Shown whole up to these limits.
    private static let collapseOverChars = 1_000
    private static let collapseOverLines = 16
    /// Roughly what stays visible of a collapsed message.
    private static let collapsedChars = 700
    private static let collapsedLines = 12

    /// The opening of a long message, cut at a word or line break and ended
    /// with "…", or nil when the message is short enough to show whole.
    nonisolated static func collapsedText(_ text: String) -> String? {
        let utf16 = text.utf16
        let lineCount = text.reduce(into: 1) { count, ch in if ch == "\n" { count += 1 } }
        guard utf16.count > collapseOverChars || lineCount > collapseOverLines else { return nil }

        var cut = text.startIndex
        var chars = 0
        var lines = 1
        for index in text.indices {
            if chars >= collapsedChars { break }
            if text[index] == "\n" {
                lines += 1
                if lines > collapsedLines { break }
            }
            chars += 1
            cut = text.index(after: index)
        }
        var head = text[..<cut]
        // Back off to the last space or line break so no word is split.
        if cut < text.endIndex,
           let space = head.lastIndex(where: { $0 == " " || $0 == "\n" }),
           text.distance(from: space, to: cut) < 80 {
            head = head[..<space]
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Media caption: the backend fills `text` with a literal "[IMAGE]" /
    /// "[VIDEO]" placeholder when the message has no real caption, and
    /// prefixes real captions with the same tag ("[IMAGE] Please call…").
    /// The thumbnail already says what the attachment is, so drop the tag.
    @ViewBuilder
    private var caption: some View {
        let cleaned = Self.strippedCaption(message.text)
        if !cleaned.isEmpty {
            Text(Linkify.attributed(cleaned))
                .font(bodyFont)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var documentCaption: some View {
        let cleaned = Self.strippedDocumentCaption(message.text, fileName: message.fileName)
        if !cleaned.isEmpty {
            Text(Linkify.attributed(cleaned))
                .font(bodyFont)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    nonisolated static func isPlaceholderCaption(_ text: String) -> Bool {
        strippedCaption(text).isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "[IMAGE] Please call me" → "Please call me"; bare "[IMAGE]" → "".
    nonisolated static func strippedCaption(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for tag in ["[IMAGE]", "[VIDEO]", "[AUDIO]", "[DOCUMENT]", "[DOC]", "[STICKER]"] {
            if t.hasPrefix(tag) {
                t = String(t.dropFirst(tag.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        return t
    }

    nonisolated static func strippedDocumentCaption(_ text: String, fileName: String) -> String {
        var caption = strippedCaption(text)
        let name = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, caption.hasPrefix(name) {
            caption = String(caption.dropFirst(name.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return caption
    }

    private var senderName: some View {
        let id = message.contactID.isEmpty ? message.senderID : message.contactID
        return Text(message.contactName)
            .font(AppTypography.font(size: 14, scale: zoomScale, weight: .semibold))
            .foregroundStyle(ColorPalette.color(forID: id, palette: palette))
    }

    /// Compact WhatsApp-style reaction pill, grouped by emoji so repeated
    /// reactions show a count without making the message row excessively wide.
    private var reactionBar: some View {
        HStack(spacing: 5) {
            ForEach(reactionSummaries) { summary in
                HStack(spacing: 2) {
                    Text(summary.emoji)
                        .font(AppTypography.font(size: 16, scale: zoomScale))
                    if summary.count > 1 {
                        Text("\(summary.count)")
                            .font(AppTypography.font(size: 13, scale: zoomScale))
                            .foregroundStyle(.primary.opacity(0.8))
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Self.reactionPillFill, in: Capsule())
        // WhatsApp rings the pill in the thread's background colour so it
        // reads as a separate chip where it overlaps the bubble.
        .overlay {
            Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reactionAccessibilityLabel)
    }

    private var reactionSummaries: [ReactionSummary] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for reaction in message.reactions where !reaction.emoji.isEmpty {
            if counts[reaction.emoji] == nil {
                order.append(reaction.emoji)
            }
            counts[reaction.emoji, default: 0] += 1
        }
        return order.map { ReactionSummary(emoji: $0, count: counts[$0, default: 0]) }
    }

    private var reactionAccessibilityLabel: String {
        reactionSummaries.map { summary in
            summary.count == 1 ? summary.emoji : "\(summary.emoji), \(summary.count) reactions"
        }.joined(separator: ", ")
    }

    private struct ReactionSummary: Identifiable {
        let emoji: String
        let count: Int
        var id: String { emoji }
    }

    private var forwardedBadge: some View {
        Label("Forwarded", systemImage: "arrowshape.turn.up.right")
            .font(AppTypography.font(size: 11, scale: zoomScale))
            .foregroundStyle(.secondary)
    }

    private var timestampLine: some View {
        HStack(spacing: 4) {
            if message.edited {
                Text("Edited")
                    .font(AppTypography.font(size: 12, scale: zoomScale))
                    .foregroundStyle(.secondary)
            }
            Text(message.timestamp, format: .dateTime.hour().minute())
                .font(AppTypography.font(size: 12, scale: zoomScale))
                .foregroundStyle(.secondary)
            if message.fromMe {
                statusTicks
            }
        }
    }

    private var pollCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message.text.isEmpty ? "Poll" : message.text)
                .font(bodyFont.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)

            Label(pollSelectionLabel, systemImage: "checkmark.circle")
                .font(AppTypography.font(size: 12, scale: zoomScale))
                .foregroundStyle(.secondary)

            ForEach(Array(message.pollOptions.enumerated()), id: \.offset) { _, option in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 9) {
                        ZStack {
                            Circle()
                                .stroke(option.selected ? Color.accentColor : Color.secondary, lineWidth: 1.5)
                            if option.selected {
                                Circle()
                                    .fill(Color.accentColor)
                                    .padding(4)
                            }
                        }
                        .frame(width: 20, height: 20)

                        Text(option.text)
                            .font(AppTypography.font(size: 14, scale: zoomScale))
                            .lineLimit(2)
                        Spacer(minLength: 12)
                        Text("\(option.votes)")
                            .font(AppTypography.font(size: 12, scale: zoomScale, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: pollProgress(for: option))
                        .progressViewStyle(.linear)
                        .tint(option.selected ? Color.accentColor : Color.secondary.opacity(0.55))
                        .padding(.leading, 29)
                }
            }

            timestampLine
                .frame(maxWidth: .infinity, alignment: .trailing)

            Divider()
            Text("View votes")
                .font(AppTypography.font(size: 13, scale: zoomScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .frame(width: 340, alignment: .leading)
    }

    private var usesInlineTimestamp: Bool {
        guard translation?.isEmpty != false,
              transcription?.isEmpty != false,
              savedPath?.isEmpty != false,
              !isRevoked else {
            return false
        }
        switch message.kind {
        case .text, .unknown:
            return true
        case .image, .video, .audio, .document, .sticker, .poll:
            return false
        }
    }

    private var pollSelectionLabel: String {
        message.pollSelectableOptionsCount == 1 ? "Select one" : "Select one or more"
    }

    private func pollProgress(for option: MessagePollOption) -> Double {
        let totalVotes = message.pollOptions.reduce(0) { $0 + $1.votes }
        guard totalVotes > 0 else { return 0 }
        return Double(option.votes) / Double(totalVotes)
    }

    /// WhatsApp tick marks: clock while pending, ✓ sent, ✓✓ delivered,
    /// ✓✓ in blue once read. Nothing for incoming messages.
    @ViewBuilder
    private var statusTicks: some View {
        if message.isOptimistic || message.status == .pending {
            Image(systemName: "clock")
                .font(AppTypography.font(size: 11, scale: zoomScale))
                .foregroundStyle(.secondary)
        } else {
            switch message.status {
            case .sent:      ticks(double: false, color: .secondary)
            case .delivered: ticks(double: true, color: .secondary)
            case .read:      ticks(double: true, color: Self.readBlue)
            case .pending, .unknown: EmptyView()
            }
        }
    }

    /// WhatsApp's read-receipt blue (#53BDEB).
    private static let readBlue = Color(red: 83 / 255, green: 189 / 255, blue: 235 / 255)

    private func ticks(double: Bool, color: Color) -> some View {
        HStack(spacing: -4.5) {
            Image(systemName: "checkmark")
            if double {
                Image(systemName: "checkmark")
            }
        }
        .font(AppTypography.font(size: 11, scale: zoomScale, weight: .semibold))
        .foregroundStyle(color)
    }

    private func annotation(prefix: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(prefix)
                .font(AppTypography.font(size: 12, scale: zoomScale, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(text)
                .font(AppTypography.font(size: 12, scale: zoomScale))
                .foregroundStyle(.secondary)
        }
    }

    /// Transcripts and translations: body-sized (they ARE the message
    /// content, unlike metadata annotations like "saved to…") and broken
    /// into readable paragraphs. Only the little tag stays small.
    private func derivedTextView(tag: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(tag)
                .font(AppTypography.font(size: 12, scale: zoomScale, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(TranscriptFormatting.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(bodyFont)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func attachmentCard(icon: String, label: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            Text(label)
                .font(bodyFont)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var documentCard: some View {
        Button {
            onOpenAttachment?()
        } label: {
            VStack(spacing: 0) {
                MediaThumbnail(message: message)

                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(red: 0.88, green: 0.08, blue: 0.25))
                        Text("PDF")
                            .font(AppTypography.font(size: 8, scale: zoomScale, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 30, height: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(message.fileName.isEmpty ? "Document" : message.fileName)
                            .font(AppTypography.font(size: 14, scale: zoomScale, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !documentMetadata.isEmpty {
                            Text(documentMetadata)
                                .font(AppTypography.font(size: 11, scale: zoomScale))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(10)
                .frame(width: 340, alignment: .leading)
                .background(Color.black.opacity(0.12))
            }
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(onOpenAttachment == nil)
        .help("Download and open \(message.fileName.isEmpty ? "document" : message.fileName)")
        .accessibilityLabel("Download and open \(message.fileName.isEmpty ? "document" : message.fileName)")
    }

    private var documentMetadata: String {
        var parts: [String] = []
        if message.pageCount > 0 {
            parts.append("\(message.pageCount) page\(message.pageCount == 1 ? "" : "s")")
        }
        if message.fileSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: message.fileSize, countStyle: .file))
        }
        let fileExtension = (message.fileName as NSString).pathExtension.lowercased()
        if !fileExtension.isEmpty {
            parts.append(fileExtension)
        }
        return parts.joined(separator: " • ")
    }

    private var isSticker: Bool { message.kind == .sticker }

    /// An opaque stand-in for the incoming bubble, for chips (sticker sender
    /// and time) that sit directly on the thread background.
    private static let incomingBubble = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.20, alpha: 1)
            : NSColor(calibratedWhite: 0.94, alpha: 1)
    })

    /// WhatsApp's reaction chip: a solid surface a step lighter than the
    /// incoming bubble in dark mode, white in light mode.
    private static let reactionPillFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedWhite: 0.24, alpha: 1)
            : NSColor.white
    })

    private var bubbleBackground: Color {
        message.fromMe
            ? Color.accentColor.opacity(0.18)
            : Color.secondary.opacity(0.10)
    }

    private var bodyFont: Font {
        AppTypography.font(size: Self.bodyPointSize, scale: zoomScale)
    }

    private var usesCompactMediaLayout: Bool {
        guard !message.isOptimistic,
              message.kind == .image || message.kind == .video,
              Self.strippedCaption(message.text).isEmpty else {
            return false
        }
        return transcription?.isEmpty != false
            && translation?.isEmpty != false
            && savedPath?.isEmpty != false
    }
}

/// Limits how wide a view may grow without making it any wider than it
/// needs. `.frame(maxWidth:)` would instead stretch every bubble, even a
/// one-word one, to the full limit.
/// The reaction pill and its details popover. It alone needs the store and
/// connection (names, avatars, sending), so bubbles themselves don't watch
/// the store and redraw on every change to it. Both are re-injected because
/// popover content is hosted in its own window.
private struct ReactionPillButton<Label: View>: View {
    let message: Message
    let palette: [String]
    let label: Label
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var connection: AppConnection
    @State private var showingReactions = false

    init(message: Message, palette: [String], @ViewBuilder label: () -> Label) {
        self.message = message
        self.palette = palette
        self.label = label()
    }

    var body: some View {
        Button { showingReactions = true } label: { label }
            .buttonStyle(.plain)
            .help("See reactions")
            .popover(isPresented: $showingReactions, arrowEdge: .top) {
                ReactionDetailsView(message: message, palette: palette) {
                    showingReactions = false
                }
                .environmentObject(store)
                .environmentObject(connection)
            }
    }
}

private struct CappedWidthLayout: Layout {
    var maxWidth: CGFloat

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? maxWidth, maxWidth), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(childProposal(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }

    // The defaults for these two ask the bubble's text for its preferred
    // spacing and alignment guides, which lays all of its text out a second
    // time. Nothing around the bubble uses either, so answer directly with
    // what a plain view would.
    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing {
        ViewSpacing()
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}

private extension View {
    func cappedWidth(_ maxWidth: CGFloat) -> some View {
        CappedWidthLayout(maxWidth: maxWidth) { self }
    }
}
