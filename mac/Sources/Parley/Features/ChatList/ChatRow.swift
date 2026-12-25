import SwiftUI

/// One chat in the list, laid out like the native WhatsApp chat list: a
/// 48 pt avatar, the name and last-activity time on the first line, and the
/// last message (ticks, sender, media icon, text) with mute/pin/unread
/// indicators on the second.
struct ChatRow: View, Equatable {
    let chat: Chat
    /// The chat's newest message, summarised on the second line.
    let previewMessage: Message?
    let palette: [String]
    let isSelected: Bool
    /// Whether WhatsApp is connected; the avatar retries its photo when it is.
    let connected: Bool
    @Environment(\.interfaceZoomScale) private var zoomScale

    /// Selecting a chat changes the store, which re-runs the whole list;
    /// with this, only rows whose content changed are redrawn.
    nonisolated static func == (lhs: ChatRow, rhs: ChatRow) -> Bool {
        lhs.chat == rhs.chat
            && lhs.previewMessage == rhs.previewMessage
            && lhs.palette == rhs.palette
            && lhs.isSelected == rhs.isSelected
            && lhs.connected == rhs.connected
    }

    private var preview: ChatPreview {
        PreviewLine.render(for: previewMessage, isGroup: chat.isGroup)
    }

    static let avatarSize: CGFloat = 48
    static let avatarSpacing: CGFloat = 12

    var body: some View {
        HStack(alignment: .center, spacing: Self.avatarSpacing) {
            AvatarView(chatID: chat.id, name: chat.name, palette: palette, connected: connected, size: Self.avatarSize * zoomScale)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(chat.name)
                        .font(AppTypography.font(size: 15.5, scale: zoomScale, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 6)
                    timestamp
                }
                HStack(alignment: .center, spacing: 6) {
                    previewLine
                    Spacer(minLength: 4)
                    indicators
                }
            }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Re-evaluated every minute, so "Yesterday" and friends roll over
    /// without waiting for the chat itself to change.
    private var timestamp: some View {
        TimelineView(.everyMinute) { context in
            Text(timestampText(now: context.date))
                .font(AppTypography.font(size: 12.5, scale: zoomScale))
                .foregroundStyle(chat.unread > 0 ? WhatsAppUnreadStyle.green : Color.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var previewLine: some View {
        HStack(alignment: .center, spacing: 3) {
            if let status = preview.status {
                DeliveryTicks(status: status, size: 13 * zoomScale)
            }
            if let icon = preview.icon {
                Image(systemName: icon)
                    .font(AppTypography.font(size: 12.5, scale: zoomScale))
                    .foregroundStyle(.secondary)
            }
            previewText
                .font(AppTypography.font(size: 14, scale: zoomScale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var previewText: Text {
        // Keep the row height stable before a preview arrives — a space
        // placeholder instead of collapsing the line.
        let body = Text(preview.text.isEmpty ? " " : preview.text)
        let styled = preview.isDeleted ? body.italic() : body
        if let sender = preview.sender {
            return Text("\(sender): ") + styled
        }
        return styled
    }

    @ViewBuilder
    private var indicators: some View {
        HStack(spacing: 6) {
            if chat.muted {
                Image(systemName: "bell.slash.fill")
                    .font(AppTypography.font(size: 12.5, scale: zoomScale))
                    .foregroundStyle(.secondary)
            }
            if chat.pinned {
                Image(systemName: "pin.fill")
                    .font(AppTypography.font(size: 12, scale: zoomScale))
                    .rotationEffect(.degrees(45))
                    .foregroundStyle(.secondary)
            }
            if chat.unread > 0 {
                UnreadBadge(count: chat.unread)
            }
        }
    }

    private var accessibilityDescription: String {
        var parts: [String] = [chat.name]
        if chat.isGroup { parts.append("group chat") }
        if chat.muted { parts.append("muted") }
        if chat.unread > 0 { parts.append("\(chat.unread) unread") }
        if !preview.text.isEmpty {
            parts.append(preview.sender.map { "\($0): \(preview.text)" } ?? preview.text)
        }
        return parts.joined(separator: ", ")
    }

    private func timestampText(now: Date) -> String {
        guard chat.lastMessage.timeIntervalSince1970 > 0 else { return "" }
        return RelativeTime.chatList(chat.lastMessage, now: now)
    }
}

/// WhatsApp's tick marks: clock while sending, one grey check once the
/// server has it, two grey checks when delivered, two blue checks when read.
struct DeliveryTicks: View {
    let status: MessageStatus
    let size: CGFloat

    /// WhatsApp's read-receipt blue (#53BDEB).
    static let readBlue = Color(red: 83 / 255, green: 189 / 255, blue: 235 / 255)

    var body: some View {
        switch status {
        case .pending:
            Image(systemName: "clock")
                .font(.system(size: size * 0.85))
                .foregroundStyle(.secondary)
        case .sent:
            checks(double: false, color: .secondary)
        case .delivered:
            checks(double: true, color: .secondary)
        case .read:
            checks(double: true, color: Self.readBlue)
        case .unknown:
            EmptyView()
        }
    }

    private func checks(double: Bool, color: Color) -> some View {
        HStack(spacing: -size * 0.42) {
            Image(systemName: "checkmark")
            if double {
                Image(systemName: "checkmark")
            }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(color)
    }
}

private struct UnreadBadge: View {
    let count: Int
    @Environment(\.interfaceZoomScale) private var zoomScale

    var body: some View {
        Text(label)
            .font(AppTypography.font(size: 12, scale: zoomScale, weight: .semibold))
            .foregroundStyle(WhatsAppUnreadStyle.label)
            .padding(.horizontal, 6 * zoomScale)
            .frame(minWidth: 20 * zoomScale, minHeight: 20 * zoomScale)
            .background(Capsule().fill(WhatsAppUnreadStyle.green))
            .accessibilityLabel("\(count) unread")
    }

    private var label: String {
        count > 99 ? "99+" : String(count)
    }
}

enum WhatsAppUnreadStyle {
    static let green = Color(red: 37 / 255, green: 211 / 255, blue: 102 / 255)
    static let label = Color(red: 11 / 255, green: 20 / 255, blue: 26 / 255)
}
