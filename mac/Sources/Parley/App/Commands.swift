import SwiftUI

/// Menu / shortcut bindings. Wired up through `CommandsBuilder` in the App
/// scene. Concrete handlers are added incrementally — this stub exists so the
/// scaffold compiles. (PRD §4.10.)
struct ParleyCommands: Commands {
    @ObservedObject var store: AppStore
    @ObservedObject var connection: AppConnection
    @ObservedObject var interfaceZoom: InterfaceZoomController
    @Environment(\.openWindow) private var openWindow

    private func selectedMessage() -> Message? {
        guard let id = store.selectedMessageID,
              let chatID = store.selectedChatID,
              let list = store.messagesByChat[chatID]
        else { return nil }
        return list.first { $0.id == id }
    }

    private func messageIsFromMe(_ id: String?) -> Bool {
        guard let id else { return false }
        return store.messagesByChat.values.flatMap { $0 }.first { $0.id == id }?.fromMe ?? false
    }

    /// Copy the most useful text for the selected message. Mirrors the TUI's
    /// `c` shortcut, which prefers the transcript, then the translation, then
    /// the raw body (`tui/src/main.rs:677-692`).
    private func copySelectedText() {
        guard let msg = selectedMessage() else { return }
        let text = store.transcriptions[msg.id]
            ?? store.translations[msg.id]
            ?? (msg.text.isEmpty ? nil : msg.text)
        guard let text else {
            store.toasts.append(.init(severity: .info, text: "Nothing to copy on this message"))
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        store.toasts.append(.init(severity: .success, text: "Copied"))
    }

    private func translateSelected() {
        guard let msg = selectedMessage() else { return }
        guard !msg.text.isEmpty else {
            store.toasts.append(.init(severity: .info, text: "No text to translate on this message"))
            return
        }
        store.forceTranslate(msg.id)
    }

    private func saveAttachment() {
        guard let msg = selectedMessage() else { return }
        guard msg.hasAttachment else {
            store.toasts.append(.init(severity: .info, text: "No attachment on this message"))
            return
        }
        store.downloadMedia(msg.id)
    }

    private func openAttachment() {
        guard let msg = selectedMessage() else { return }
        guard msg.hasAttachment else {
            store.toasts.append(.init(severity: .info, text: "No attachment on this message"))
            return
        }
        store.openMedia(msg.id)
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Parley") {
                NSApplication.shared.orderFrontStandardAboutPanel(options: [
                    .applicationName: "Parley",
                    .applicationVersion: Bundle.main.shortVersion,
                    .credits: NSAttributedString(
                        string: "Messaging with built-in transcription and translation.",
                        attributes: [.font: NSFont.systemFont(ofSize: 11)]
                    ),
                ])
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Group…") { store.createGroupVisible = true }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandMenu("Chat") {
            Button("Toggle Unread Filter") { store.filter.unreadOnly.toggle() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Mark Current Chat Unread") {
                if let id = store.selectedChatID { store.markUnread(id) }
            }
            .keyboardShortcut("u", modifiers: .command)
            .disabled(store.selectedChatID == nil)
            Divider()
            Button("Previous Chat") { store.selectPreviousChat() }
                .keyboardShortcut("[", modifiers: .command)
            Button("Next Chat") { store.selectNextChat() }
                .keyboardShortcut("]", modifiers: .command)
            Button("Next Unread Chat") { store.jumpToNextUnread() }
                .keyboardShortcut("u", modifiers: [.command, .option])
            Divider()
            Button("Write Message") { store.composerFocusToken += 1 }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(store.selectedChatID == nil)
            Divider()
            Button("Load Older Messages") { store.requestBacklog() }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(store.selectedChatID == nil)
        }
        CommandMenu("Account") {
            Button("Connect Phone") { store.connectPhone() }
            Button("Disconnect Phone") { store.disconnect() }
            Divider()
            Button("Log Out…") { store.requestLogoutConfirmation = true }
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Conversation") {
                store.inChatSearchVisible.toggle()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(store.selectedChatID == nil)
            Button("Search Chats") { store.searchFocusToken += 1 }
                .keyboardShortcut("l", modifiers: .command)
            // ⌘K alias — the "quick switcher" muscle memory from Slack &
            // friends; identical to ⌘L.
            Button("Quick Open…") { store.searchFocusToken += 1 }
                .keyboardShortcut("k", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Zoom In") { interfaceZoom.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!interfaceZoom.canZoomIn)
            Button("Zoom Out") { interfaceZoom.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!interfaceZoom.canZoomOut)
            Button("Actual Size") { interfaceZoom.reset() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!interfaceZoom.canReset)
        }
        CommandGroup(replacing: .help) {
            // ⌘/ — macOS reserves ⌘? (⌘⇧/) for the system Help-menu search,
            // so the PRD's chord can never reach us.
            Button("Keyboard Shortcuts") { openWindow(id: "help") }
                .keyboardShortcut("/", modifiers: [.command])
        }
        CommandMenu("Message") {
            Button("Copy Text") { copySelectedText() }
                // Leave ⌘C to the standard responder chain so a highlighted
                // range inside a message copies exactly what the user selected.
                // ⇧⌘C remains the convenient whole-message shortcut.
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(store.selectedMessageID == nil)
            Button("Translate") { translateSelected() }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(store.selectedMessageID == nil)
            Divider()
            Button("Save Attachment…") { saveAttachment() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(store.selectedMessageID == nil)
            Button("Open Attachment") { openAttachment() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(store.selectedMessageID == nil)
            Divider()
            Button("Delete for Everyone…") {
                store.requestRevokeConfirmation = (store.selectedMessageID != nil)
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(store.selectedMessageID == nil || !messageIsFromMe(store.selectedMessageID))
        }
    }
}
