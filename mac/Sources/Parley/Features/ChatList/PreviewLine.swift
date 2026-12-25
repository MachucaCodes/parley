import Foundation

/// The parts of a chat row's second line, laid out like WhatsApp: delivery
/// ticks for our own last message, the sender's name in groups, a media
/// icon, then the text.
struct ChatPreview: Equatable {
    /// Tick marks for our own last message; nil for incoming messages.
    var status: MessageStatus?
    /// "Name: " prefix for someone else's message in a group.
    var sender: String?
    /// SF Symbol drawn before the text (camera for a photo, mic for audio…).
    var icon: String?
    var text: String
    /// Deleted messages are shown in italics, as WhatsApp does.
    var isDeleted = false

    static let empty = ChatPreview(text: "")
}

/// Builds the one-line preview shown on each chat row (PRD §4.2), matching
/// the native WhatsApp chat list.
enum PreviewLine {
    static func render(for message: Message?, isGroup: Bool) -> ChatPreview {
        guard let m = message else { return .empty }
        var preview = ChatPreview(text: "")
        if m.fromMe {
            preview.status = m.isOptimistic ? .pending : m.status
        } else if isGroup {
            let name = senderName(m)
            if !name.isEmpty { preview.sender = name }
        }

        let raw = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("[message revoked]") {
            preview.icon = "nosign"
            preview.text = m.fromMe ? "You deleted this message" : "This message was deleted"
            preview.isDeleted = true
            preview.status = nil
            return preview
        }

        let caption = singleLine(MessageBubble.strippedCaption(m.text))
        switch m.kind {
        case .text:
            preview.text = singleLine(m.text)
        case .sticker:
            preview.icon = "note"
            preview.text = "Sticker"
        case .image:
            preview.icon = "camera.fill"
            preview.text = caption.isEmpty ? "Photo" : caption
        case .video:
            preview.icon = "video.fill"
            preview.text = caption.isEmpty ? "Video" : caption
        case .audio:
            preview.icon = "mic.fill"
            preview.text = audioDuration(raw) ?? "Voice message"
        case .document:
            preview.icon = "doc.fill"
            let name = m.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            preview.text = name.isEmpty ? (caption.isEmpty ? "Document" : caption) : name
        case .poll:
            preview.icon = "chart.bar.fill"
            preview.text = m.text.isEmpty ? "Poll" : singleLine(m.text)
        case .unknown:
            if raw.hasPrefix("[CONTACT]") {
                preview.icon = "person.crop.circle.fill"
                let names = raw.dropFirst("[CONTACT]".count).trimmingCharacters(in: .whitespaces)
                preview.text = names.isEmpty ? "Contact" : names
            } else {
                preview.text = raw.isEmpty ? "Message" : singleLine(raw)
            }
        }
        if m.forwarded, preview.icon == nil {
            preview.icon = "arrowshape.turn.up.right.fill"
        }
        return preview
    }

    /// WhatsApp labels group messages with the sender's first name when the
    /// contact is saved, otherwise the full push name.
    private static func senderName(_ m: Message) -> String {
        let short = m.contactShort.trimmingCharacters(in: .whitespaces)
        if !short.isEmpty, !looksLikeNumber(short) { return short }
        let name = m.contactName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        return short
    }

    private static func looksLikeNumber(_ s: String) -> Bool {
        s.allSatisfy { $0.isNumber || $0 == "+" || $0 == ":" || $0 == " " }
    }

    /// "[AUDIO 0:18]" → "0:18".
    private static func audioDuration(_ raw: String) -> String? {
        guard raw.hasPrefix("[AUDIO "), let close = raw.firstIndex(of: "]") else { return nil }
        let start = raw.index(raw.startIndex, offsetBy: "[AUDIO ".count)
        guard start < close else { return nil }
        let duration = raw[start..<close].trimmingCharacters(in: .whitespaces)
        return duration.isEmpty ? nil : duration
    }

    private static func singleLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
