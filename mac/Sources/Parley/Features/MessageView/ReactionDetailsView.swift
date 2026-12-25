import SwiftUI

/// WhatsApp's reaction details popover: a count header, filter chips (add
/// reaction, All, one per emoji), and who reacted with what. Clicking your
/// own row removes your reaction; the add chip offers the quick-reaction set.
struct ReactionDetailsView: View {
    let message: Message
    let palette: [String]
    var dismiss: () -> Void

    @EnvironmentObject private var store: AppStore
    @State private var filter: String?
    @State private var showingPicker = false

    /// WhatsApp's default quick reactions.
    static let quickReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(header)
                .font(.system(size: 14, weight: .semibold))

            HStack(spacing: 8) {
                addChip
                if summaries.count > 1 {
                    chip(selected: filter == nil) { filter = nil } label: {
                        Text("All \(reactions.count)")
                            .font(.system(size: 13, weight: .medium))
                    }
                }
                ForEach(summaries, id: \.emoji) { summary in
                    chip(selected: filter == summary.emoji || (summaries.count == 1 && filter == nil)) {
                        filter = summaries.count == 1 ? nil : summary.emoji
                    } label: {
                        HStack(spacing: 5) {
                            Text(summary.emoji).font(.system(size: 17))
                            Text("\(summary.count)")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if showingPicker {
                HStack(spacing: 4) {
                    ForEach(Self.quickReactions, id: \.self) { emoji in
                        Button {
                            react(emoji == myEmoji ? "" : emoji)
                        } label: {
                            Text(emoji)
                                .font(.system(size: 22))
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle().fill(emoji == myEmoji ? Color.secondary.opacity(0.25) : .clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(emoji == myEmoji ? "Remove your reaction" : "React with \(emoji)")
                    }
                }
            }

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(visibleReactions, id: \.senderID) { reaction in
                        row(for: reaction)
                    }
                }
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }

    // MARK: - Pieces

    private var addChip: some View {
        chip(selected: showingPicker) { showingPicker.toggle() } label: {
            Image(systemName: "face.smiling")
                .font(.system(size: 17))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "plus")
                        .font(.system(size: 8, weight: .bold))
                        .offset(x: 5, y: -3)
                }
                .foregroundStyle(.secondary)
        }
        .help("Add a reaction")
    }

    private func chip<Label: View>(
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .frame(minWidth: 44)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(selected ? Color.secondary.opacity(0.2) : .clear))
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func row(for reaction: MessageReaction) -> some View {
        let isMine = reaction.senderID == AppStore.selfReactionSenderID
        let name = store.reactorName(reaction.senderID, inChat: message.chatID)
        let content = HStack(spacing: 12) {
            if isMine {
                Circle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 36, height: 36)
                    .overlay(Image(systemName: "person.fill").foregroundStyle(.secondary))
            } else {
                AvatarView(chatID: reaction.senderID, name: name, palette: palette, connected: store.status.connected, size: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 14))
                    .lineLimit(1)
                if isMine {
                    Text("Click to remove")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(reaction.emoji).font(.system(size: 22))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())

        if isMine {
            Button { react("") } label: { content }
                .buttonStyle(.plain)
                .help("Remove your reaction")
        } else {
            content
        }
    }

    // MARK: - Data

    private var reactions: [MessageReaction] {
        // Our own reaction first, as WhatsApp lists it.
        let all = message.reactions.filter { !$0.emoji.isEmpty }
        return all.filter { $0.senderID == AppStore.selfReactionSenderID }
            + all.filter { $0.senderID != AppStore.selfReactionSenderID }
    }

    private var visibleReactions: [MessageReaction] {
        guard let filter else { return reactions }
        return reactions.filter { $0.emoji == filter }
    }

    private var summaries: [(emoji: String, count: Int)] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for reaction in reactions {
            if counts[reaction.emoji] == nil { order.append(reaction.emoji) }
            counts[reaction.emoji, default: 0] += 1
        }
        return order.map { ($0, counts[$0, default: 0]) }
    }

    private var myEmoji: String? {
        reactions.first { $0.senderID == AppStore.selfReactionSenderID }?.emoji
    }

    private var header: String {
        reactions.count == 1 ? "1 Reaction" : "\(reactions.count) Reactions"
    }

    private func react(_ emoji: String) {
        store.react(to: message.id, chatID: message.chatID, emoji: emoji)
        dismiss()
    }
}
