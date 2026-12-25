import SwiftUI

/// Cheat-sheet window. Mirrors the layout of `tui/src/help.rs` so power users
/// who came from the TUI can find the same shortcuts here. PRD §4.10.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Keyboard Shortcuts")
                    .font(.largeTitle.weight(.semibold))

                section("Find & Message — the fast loop", entries: [
                    ("⌘L or ⌘K", "Focus chat search"),
                    ("type a name", "Filter chats; top hit auto-highlights"),
                    ("↑/↓", "Walk the results without leaving the field"),
                    ("Return", "Open the chat, cursor in the message box"),
                    ("type + Return", "Send"),
                    ("Esc", "Hop back to search for the next person"),
                ])

                section("Navigation", entries: [
                    ("⌘[", "Previous chat"),
                    ("⌘]", "Next chat"),
                    ("⌘⌥U", "Jump to next unread chat"),
                    ("⌘J", "Focus the message box in the current chat"),
                    ("↑/↓ or click", "Probe-select chat (3 s window before backend marks read)"),
                    ("Return / double-click", "Commit selection + focus message box"),
                ])

                section("Search & Filtering", entries: [
                    ("⌘⇧U", "Toggle unread-only filter"),
                    ("⌘F", "Find in conversation"),
                    ("Esc", "Clear active text filter"),
                ])

                section("Composing", entries: [
                    ("Return", "Send"),
                    ("⇧Return", "Insert newline"),
                    ("Esc", "Jump back to chat search"),
                    ("Paperclip", "Attach a file via Open Panel"),
                    ("Drag-and-drop", "Send a file as media"),
                    ("Clipboard button", "Send the image on the clipboard"),
                ])

                section("Reading", entries: [
                    ("⌘B", "Load older messages (RequestBacklog)"),
                    ("⌘U", "Mark current chat unread"),
                    ("Auto-scroll", "Pinned to bottom unless you scroll up"),
                    ("Pill", "Click to jump back to the latest"),
                ])

                section("Messages", entries: [
                    ("⌘C", "Copy highlighted text"),
                    ("⇧⌘C", "Copy whole message (prefers transcript, then translation)"),
                    ("⌘T", "Translate the selected message"),
                    ("⌘S", "Save attachment to Downloads"),
                    ("⌘O", "Open attachment in default app"),
                    ("⌘⌫", "Delete message for everyone (with confirmation)"),
                ])

                section("App", entries: [
                    ("⌘N", "New group"),
                    ("⌘⌥I", "Toggle the chat-info sidebar"),
                    ("⌘,", "Open Settings"),
                    ("⌘/", "Show this help window"),
                    ("⌘Q", "Quit (honours Keep-backend setting)"),
                ])
            }
            .padding(28)
        }
        .frame(width: 560, height: 600, alignment: .topLeading)
    }

    private func section(_ title: String, entries: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.0)
                        .font(.system(.body, design: .monospaced).weight(.medium))
                        .frame(width: 140, alignment: .leading)
                        .foregroundStyle(.tint)
                    Text(entry.1).foregroundStyle(.primary)
                }
            }
        }
    }
}
