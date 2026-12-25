import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChatListView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.interfaceZoomScale) private var zoomScale

    /// The list compares every row it holds on each update, and selecting a
    /// chat is an update; with over a thousand chats that alone was slow
    /// enough to delay opening the chat. So each section holds this many
    /// rows at first and grows by as many again as the user scrolls to its
    /// end. Search still covers every chat.
    static let rowPageSize = 150
    @State private var rowLimit = ChatListView.rowPageSize

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            chatList
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            SearchField(
                placeholder: "Search chats",
                text: $store.filter.text,
                focusToken: store.searchFocusToken,
                // The find-a-person flow, all from the keyboard: type a name,
                // ↑/↓ through the filtered results, Enter opens the chat with
                // the cursor already in the composer (PRD §4.10).
                onMoveUp: { store.selectPreviousChat() },
                onMoveDown: { store.selectNextChat() },
                onSubmit: { store.commitSearchSelection() }
            )
            .onChange(of: store.filter.text) { _, _ in
                store.ensureVisibleSelection()
            }
            Button {
                store.filter.unreadOnly.toggle()
            } label: {
                Image(systemName: store.filter.unreadOnly ? "envelope.badge.fill" : "envelope")
                    .foregroundStyle(store.filter.unreadOnly ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .help(store.filter.unreadOnly ? "Show all chats" : "Show unread only (⌘⇧U)")
        }
        .padding(8)
    }

    private var chatList: some View {
        ScrollViewReader { proxy in
            chatListContent
                // ⌘[ / ⌘] change the selection without going through the
                // List's own key handling — keep the selected row visible.
                .onChange(of: store.selectedChatID) { _, newID in
                    guard let newID else { return }
                    revealRow(newID)
                    proxy.scrollTo(newID)
                }
        }
    }

    private var chatListContent: some View {
        List(selection: Binding(
            get: { store.selectedChatID },
            set: { newValue in
                if let id = newValue {
                    store.selectChat(id, intent: .probe)
                }
            }
        )) {
            ForEach(store.visibleSections) { section in
                Section {
                    let rows = visibleRows(for: section)
                    ForEach(rows) { chat in
                        chatRow(for: chat)
                            .tag(chat.id)
                            .onAppear {
                                if chat.id == rows.last?.id, rows.count < section.chats.count {
                                    rowLimit += Self.rowPageSize
                                }
                            }
                    }
                } header: {
                    if section.id != .all {
                        sectionHeader(for: section)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // One list-wide menu instead of a `.contextMenu` per row: a per-row
        // menu is rebuilt for every visible row whenever the store changes,
        // which made each click in the list noticeably slow. This one is built
        // only when the user right-clicks. A click selects through the List
        // binding above (a PROBE, on mouse-down like any Mac list), and a
        // double-click is the primary action, a COMMIT (PRD §5.1).
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first,
               let chat = store.chats.first(where: { $0.id == id }) {
                contextMenu(for: chat)
            }
        } primaryAction: { ids in
            guard let id = ids.first else { return }
            store.selectChat(id, intent: .commit)
        }
        // Return on a focused row settles on the chat — COMMIT (PRD §5.1) —
        // and drops the cursor into the composer so typing can start.
        .onKeyPress(.return) {
            guard let id = store.selectedChatID else { return .ignored }
            store.selectChat(id, intent: .commit)
            store.composerFocusToken += 1
            return .handled
        }
    }

    /// Honour the `Archived` collapse state in the UI: hide rows when the
    /// header is collapsed, but keep showing the header itself so the user
    /// has a place to click to re-expand.
    private func visibleRows(for section: ChatSection) -> [Chat] {
        if section.id == .archived && !store.filter.archivedExpanded {
            return []
        }
        return section.chats.count > rowLimit ? Array(section.chats.prefix(rowLimit)) : section.chats
    }

    /// Arrow keys can move the selection past the rows held so far; make
    /// sure the newly selected chat has a row to scroll to.
    private func revealRow(_ chatID: String) {
        for section in store.visibleSections {
            if let index = section.chats.firstIndex(where: { $0.id == chatID }) {
                if index >= rowLimit {
                    rowLimit = (index / Self.rowPageSize + 1) * Self.rowPageSize
                }
                return
            }
        }
    }

    private func chatRow(for chat: Chat) -> some View {
        ChatRow(
            chat: chat,
            previewMessage: newestMessage(for: chat),
            palette: store.palette,
            isSelected: store.selectedChatID == chat.id,
            connected: store.status.connected
        )
        .equatable()
        .overlay(alignment: .bottom) {
            // WhatsApp's hairline between rows starts at the text column.
            Divider()
                .padding(.leading, (ChatRow.avatarSize + ChatRow.avatarSpacing) * zoomScale)
                .offset(y: 4)
        }
    }

    /// The backend sends each chat's newest message with the chat list; a
    /// loaded thread can be newer (an optimistic send, a fresh receipt).
    private func newestMessage(for chat: Chat) -> Message? {
        let loaded = store.messagesByChat[chat.id]?.last
        guard let listed = chat.preview else { return loaded }
        guard let loaded else { return listed }
        return loaded.timestamp >= listed.timestamp ? loaded : listed
    }

    @ViewBuilder
    private func sectionHeader(for section: ChatSection) -> some View {
        switch section.id {
        case .archived:
            archivedRow
        case .inbox, .all:
            EmptyView()
        }
    }

    /// WhatsApp's "Archived" entry at the top of the list: a box icon in the
    /// avatar column and the number of archived chats with unread messages.
    private var archivedRow: some View {
        Button {
            store.filter.archivedExpanded.toggle()
        } label: {
            HStack(spacing: ChatRow.avatarSpacing) {
                Image(systemName: "archivebox")
                    .font(AppTypography.font(size: 18, scale: zoomScale))
                    .foregroundStyle(.secondary)
                    .frame(width: ChatRow.avatarSize * zoomScale)
                Text("Archived")
                    .font(AppTypography.font(size: 15.5, scale: zoomScale, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                let unreadChats = store.chats.filter { $0.archived && $0.unread > 0 }.count
                if unreadChats > 0 {
                    Text("\(unreadChats)")
                        .font(AppTypography.font(size: 13, scale: zoomScale))
                        .foregroundStyle(WhatsAppUnreadStyle.green)
                }
                Image(systemName: store.filter.archivedExpanded ? "chevron.down" : "chevron.right")
                    .font(AppTypography.font(size: 11, scale: zoomScale, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(store.filter.archivedExpanded ? "Hide archived chats" : "Show archived chats")
    }

    /// The chat-list right-click menu, in WhatsApp's order. "Open in new
    /// window" is left out: the app has a single conversation pane.
    @ViewBuilder
    private func contextMenu(for chat: Chat) -> some View {
        if store.selectedChatID == chat.id {
            Button { store.closeChat(chat.id) } label: {
                Label("Close Chat", systemImage: "xmark")
            }
        }
        if chat.unread > 0 {
            Button { store.markRead(chat.id) } label: {
                Label("Mark as read", systemImage: "checkmark.message")
            }
        } else {
            Button { store.markUnread(chat.id) } label: {
                Label("Mark as unread", systemImage: "message.badge")
            }
        }
        Button { store.setArchived(chat.id, !chat.archived) } label: {
            Label(chat.archived ? "Unarchive" : "Archive",
                  systemImage: chat.archived ? "archivebox.fill" : "archivebox")
        }
        if !chat.archived {
            Button { store.setPinned(chat.id, !chat.pinned) } label: {
                Label(chat.pinned ? "Unpin" : "Pin", systemImage: chat.pinned ? "pin.slash" : "pin")
            }
        }
        if chat.isGroup {
            Button(role: .destructive) { confirmExitGroup(chat) } label: {
                Label("Exit group", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } else if chat.blocked {
            Button { store.setBlocked(chat.id, false) } label: {
                Label("Unblock \(chat.name)", systemImage: "nosign")
            }
        } else {
            Button(role: .destructive) { confirmBlock(chat) } label: {
                Label("Block \(chat.name)", systemImage: "nosign")
            }
        }
        if chat.muted {
            Button { store.unmute(chat.id) } label: {
                Label("Unmute", systemImage: "bell")
            }
        } else {
            Menu {
                ForEach(AppStore.MuteDuration.allCases, id: \.self) { duration in
                    Button(duration.title) { store.mute(chat.id, for: duration) }
                }
            } label: {
                Label("Mute", systemImage: "bell.slash")
            }
        }
        Divider()
        Button { store.showChatInfo(chat.id) } label: {
            Label(chat.isGroup ? "Group info" : "Contact info", systemImage: "info.circle")
        }
        Button { exportChat(chat) } label: {
            Label("Export chat", systemImage: "square.and.arrow.up")
        }
        Button { confirmClear(chat) } label: {
            Label("Clear chat", systemImage: "xmark.circle")
        }
        Button(role: .destructive) { confirmDelete(chat) } label: {
            Label("Delete chat", systemImage: "trash")
        }
    }

    // MARK: - Confirmations (WhatsApp asks before these)

    private func confirmBlock(_ chat: Chat) {
        guard confirm(
            "Block \(chat.name)?",
            detail: "Blocked contacts will no longer be able to call you or send you messages.",
            action: "Block"
        ) else { return }
        store.setBlocked(chat.id, true)
    }

    private func confirmExitGroup(_ chat: Chat) {
        guard confirm("Exit \"\(chat.name)\"?", detail: "Only group admins will be notified that you left the group.", action: "Exit group") else { return }
        store.exitGroup(chat.id)
    }

    private func confirmClear(_ chat: Chat) {
        guard confirm(
            "Clear this chat?",
            detail: "All messages in \(chat.name) will be deleted from this Mac and your linked devices. The chat stays in your list.",
            action: "Clear chat"
        ) else { return }
        store.clearChat(chat.id)
    }

    private func confirmDelete(_ chat: Chat) {
        guard confirm(
            "Delete this chat?",
            detail: "\(chat.name) and all of its messages will be deleted from this Mac and your linked devices.",
            action: "Delete chat"
        ) else { return }
        store.deleteChat(chat.id)
    }

    private func confirm(_ title: String, detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func exportChat(_ chat: Chat) {
        let panel = NSSavePanel()
        panel.title = "Export Chat"
        panel.nameFieldStringValue = "WhatsApp Chat - \(chat.name.replacingOccurrences(of: "/", with: "-")).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.exportChat(chat.id, to: url)
    }
}
