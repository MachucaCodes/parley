import SwiftUI

/// Phase 2 right-sidebar pane. PRD §6.
///
/// For 1:1 chats this is a thin contact card plus shared media; for groups
/// it surfaces an editable subject, a members list (palette-coloured), and
/// add/remove/promote/demote/leave affordances.
///
/// We deliberately do NOT load member identities from the backend — the
/// proto today only exposes group membership through `MessageProto.contact_*`
/// fields. We synthesize the visible roster from the messages already loaded
/// for the chat so we avoid a stale "members" dictionary.
struct ChatInfoView: View {
    @EnvironmentObject private var store: AppStore
    let chat: Chat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if chat.isGroup {
                        GroupSubjectEditor(chat: chat)
                        GroupMembersList(chat: chat)
                        leaveGroupButton
                    } else {
                        contactCard
                    }
                    SharedMediaGallery(chat: chat)
                }
                .padding(20)
            }
        }
        .frame(width: 320)
        .background(.windowBackground)
    }

    private var header: some View {
        HStack(spacing: 12) {
            AvatarView(chatID: chat.id, name: chat.name, palette: store.palette, connected: store.status.connected, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.name).font(.headline)
                Text(chat.isGroup ? "Group" : "Contact")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                store.chatInfoVisible = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(16)
    }


    private var contactCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Details").font(.headline)
            LabeledContent("WhatsApp ID", value: chat.id)
                .font(.system(.callout, design: .monospaced))
        }
    }

    private var leaveGroupButton: some View {
        Button(role: .destructive) {
            store.leaveCurrentGroup()
            store.chatInfoVisible = false
        } label: {
            Label("Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
    }
}

// MARK: - Subject editor

private struct GroupSubjectEditor: View {
    @EnvironmentObject private var store: AppStore
    let chat: Chat
    @State private var draft: String = ""
    @State private var editing: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Subject").font(.headline)
            if editing {
                HStack {
                    TextField("Subject", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commit)
                    Button("Save", action: commit)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") {
                        editing = false
                        draft = chat.name
                    }
                }
            } else {
                HStack {
                    Text(chat.name).font(.body)
                    Spacer()
                    Button("Edit") {
                        draft = chat.name
                        editing = true
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func commit() {
        store.setGroupSubject(draft)
        editing = false
    }
}

// MARK: - Members

private struct GroupMembersList: View {
    @EnvironmentObject private var store: AppStore
    let chat: Chat
    @State private var newParticipant: String = ""

    /// Roster derived from already-loaded messages (the proto doesn't expose
    /// a dedicated member list). Each entry is a `(id, displayName)` pair.
    private var members: [(id: String, name: String)] {
        let msgs = store.messagesByChat[chat.id] ?? []
        var seen: [String: String] = [:]
        for m in msgs {
            let id = m.contactID.isEmpty ? m.senderID : m.contactID
            if id.isEmpty { continue }
            seen[id] = m.contactName.isEmpty ? id : m.contactName
        }
        return seen
            .map { (id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Members").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(members, id: \.id) { entry in
                    memberRow(id: entry.id, name: entry.name)
                }
                if members.isEmpty {
                    Text("No members loaded yet")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }

            Divider().padding(.vertical, 4)

            Text("Add Participant").font(.headline)
            HStack {
                TextField("phone@s.whatsapp.net", text: $newParticipant)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addParticipant)
                Button("Add", action: addParticipant)
                    .buttonStyle(.borderedProminent)
                    .disabled(newParticipant.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func memberRow(id: String, name: String) -> some View {
        HStack(spacing: 8) {
            // Member JIDs are valid GetAvatar targets too — contact photos
            // show up here just like in the chat list.
            AvatarView(chatID: id, name: name, palette: store.palette, connected: store.status.connected, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .lineLimit(1)
                Text(id)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                Button("Promote to Admin") {
                    store.groupMember(.promote, participants: [id])
                }
                Button("Demote") {
                    store.groupMember(.demote, participants: [id])
                }
                Divider()
                Button("Remove from Group", role: .destructive) {
                    store.groupMember(.remove, participants: [id])
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .contentShape(Rectangle())
    }

    private func addParticipant() {
        let trimmed = newParticipant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.groupMember(.add, participants: [trimmed])
        newParticipant = ""
    }
}

// MARK: - Shared media

private struct SharedMediaGallery: View {
    @EnvironmentObject private var store: AppStore
    let chat: Chat

    private var mediaMessages: [Message] {
        let msgs = store.messagesByChat[chat.id] ?? []
        return msgs.filter { msg in
            switch msg.kind {
            case .image, .video: return true
            case .text, .audio, .document, .sticker, .poll, .unknown: return false
            }
        }
        .reversed() // newest first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shared Media").font(.headline)
            if mediaMessages.isEmpty {
                Text("No images or videos")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(Array(mediaMessages.prefix(30)), id: \.id) { msg in
                        MediaThumbnail(message: msg)
                            .frame(width: 88, height: 88)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
    }
}
