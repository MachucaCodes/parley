import SwiftUI

/// `⌘N` New Group dialog. PRD §6.2 Phase 2.
///
/// Participants are entered as raw `phone@s.whatsapp.net` JIDs. Parley's
/// proto doesn't expose a contact picker so we lean on the same convention
/// the Rust TUI uses (paste from contacts, or type freehand).
struct CreateGroupSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var subject: String = ""
    @State private var participantsText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Group").font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text("Subject").font(.headline)
                TextField("Group name", text: $subject)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Participants").font(.headline)
                Text("One JID per line, e.g. `15551234567@s.whatsapp.net`")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $participantsText)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 120)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.3))
                    )
            }

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create") {
                    let parts = participantsText
                        .split(whereSeparator: { $0.isNewline || $0 == "," })
                        .map { String($0) }
                    store.createGroup(subject: subject, participants: parts)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 440, height: 360)
    }

    private var canSubmit: Bool {
        !subject.trimmingCharacters(in: .whitespaces).isEmpty
            && !participantsText.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
