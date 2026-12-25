import Foundation

/// Sectioned, sorted, filtered view of `AppStore.chats`. PRD §4.2 +
/// `tui/src/state.rs:303-318` for filter behaviour.
public struct ChatSection: Identifiable, Equatable {
    public let id: ID
    public var chats: [Chat]

    public enum ID: String, Equatable, Hashable { case inbox, archived, all }
}

extension AppStore {
    /// `Inbox` and `Archived` sections after sort + filter. When the text
    /// filter is non-empty AND `unreadOnly` is false we dissolve the
    /// boundary into a single `.all` section, matching the Rust TUI.
    public var visibleSections: [ChatSection] {
        let f = filter

        if f.hasText && !f.unreadOnly {
            // Dissolve the archived/inbox boundary, single merged list.
            let merged = sortChats(applyTextFilter(chats, query: f.text))
            return [ChatSection(id: .all, chats: merged)]
        }

        let inbox    = chats.filter { !$0.archived }
        let archived = chats.filter {  $0.archived }

        let inboxFiltered = applyFilters(inbox, filter: f)
        let archivedFiltered = applyFilters(archived, filter: f)

        // Archived sits above the inbox, as in WhatsApp's chat list.
        var sections: [ChatSection] = []
        if !archivedFiltered.isEmpty || filter.archivedExpanded {
            sections.append(ChatSection(id: .archived, chats: sortChats(archivedFiltered)))
        }
        sections.append(ChatSection(id: .inbox, chats: sortChats(inboxFiltered)))
        return sections
    }

    /// Total unread across all chats. Used for the dock badge and
    /// notifications dispatch.
    public var totalUnread: Int { chats.reduce(0) { $0 + $1.unread } }

    /// Sort by: pinned first (in inbox only), then `lastMessage` descending,
    /// then `name` ascending. Unread state does not change row position,
    /// matching the native WhatsApp client and the backend's chat ordering.
    private func sortChats(_ chats: [Chat]) -> [Chat] {
        chats.sorted { lhs, rhs in
            // Pinned float to top in inbox only (archived chats keep order).
            if lhs.archived == rhs.archived {
                if lhs.pinned != rhs.pinned, !lhs.archived {
                    return lhs.pinned && !rhs.pinned
                }
            }
            if lhs.lastMessage != rhs.lastMessage { return lhs.lastMessage > rhs.lastMessage }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func applyFilters(_ chats: [Chat], filter: ChatFilter) -> [Chat] {
        var out = chats
        if filter.unreadOnly { out = out.filter { $0.unread > 0 } }
        if filter.hasText { out = applyTextFilter(out, query: filter.text) }
        return out
    }

    private func applyTextFilter(_ chats: [Chat], query: String) -> [Chat] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return chats }
        return chats.filter { $0.name.lowercased().contains(needle) }
    }
}
