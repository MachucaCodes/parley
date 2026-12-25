import Foundation

/// Send/delivery state of an outgoing message — the WhatsApp tick marks.
/// `.unknown` for incoming messages (no ticks are drawn).
public enum MessageStatus: String, Hashable, Sendable, Codable {
    case unknown
    case pending   // clock: not yet accepted by the server
    case sent      // one grey check
    case delivered // two grey checks
    case read      // two blue checks
}

/// One participant's current emoji reaction to a message.
public struct MessageReaction: Hashable, Sendable, Codable {
    public var senderID: String
    public var emoji: String

    public init(senderID: String, emoji: String) {
        self.senderID = senderID
        self.emoji = emoji
    }
}

public struct MessagePollOption: Hashable, Sendable, Codable {
    public var text: String
    public var votes: Int
    public var selected: Bool

    public init(text: String, votes: Int, selected: Bool = false) {
        self.text = text
        self.votes = votes
        self.selected = selected
    }
}

/// Idiomatic-Swift mirror of `MessageProto`.
public struct Message: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var chatID: String
    public var senderID: String
    public var contactID: String
    public var contactName: String
    public var contactShort: String
    public var timestamp: Date
    public var fromMe: Bool
    public var forwarded: Bool
    /// The sender edited this message; `text` is the latest version.
    public var edited: Bool
    public var text: String
    public var kind: MessageKind
    public var mimeType: String
    public var fileName: String
    public var fileSize: Int64
    public var pageCount: Int
    /// Pixel size of an image, video or sticker as the sender reported it;
    /// zero when unknown. Lets the thread reserve the preview's real space
    /// before it loads, so the conversation doesn't jump.
    public var mediaWidth: Int
    public var mediaHeight: Int
    public var unread: Bool
    public var status: MessageStatus
    public var reactions: [MessageReaction]
    public var pollOptions: [MessagePollOption]
    public var pollSelectableOptionsCount: Int

    /// `true` if this message was generated locally as an optimistic
    /// placeholder before the server echoed it back. Such ids start with
    /// `local-`. We keep the flag explicitly so dedupe doesn't have to
    /// re-string-match.
    public var isOptimistic: Bool

    public init(
        id: String,
        chatID: String,
        senderID: String = "",
        contactID: String = "",
        contactName: String = "",
        contactShort: String = "",
        timestamp: Date,
        fromMe: Bool,
        forwarded: Bool = false,
        edited: Bool = false,
        text: String,
        kind: MessageKind,
        mimeType: String = "",
        fileName: String = "",
        fileSize: Int64 = 0,
        pageCount: Int = 0,
        mediaWidth: Int = 0,
        mediaHeight: Int = 0,
        unread: Bool = false,
        status: MessageStatus = .unknown,
        reactions: [MessageReaction] = [],
        pollOptions: [MessagePollOption] = [],
        pollSelectableOptionsCount: Int = 0,
        isOptimistic: Bool = false
    ) {
        self.id = id
        self.chatID = chatID
        self.senderID = senderID
        self.contactID = contactID
        self.contactName = contactName
        self.contactShort = contactShort
        self.timestamp = timestamp
        self.fromMe = fromMe
        self.forwarded = forwarded
        self.edited = edited
        self.text = text
        self.kind = kind
        self.mimeType = mimeType
        self.fileName = fileName
        self.fileSize = fileSize
        self.pageCount = pageCount
        self.mediaWidth = mediaWidth
        self.mediaHeight = mediaHeight
        self.unread = unread
        self.status = status
        self.reactions = reactions
        self.pollOptions = pollOptions
        self.pollSelectableOptionsCount = pollSelectableOptionsCount
        self.isOptimistic = isOptimistic
    }

    private enum CodingKeys: String, CodingKey {
        case id, chatID, senderID, contactID, contactName, contactShort
        case timestamp, fromMe, forwarded, edited, text, kind, mimeType, fileName
        case fileSize, pageCount, mediaWidth, mediaHeight, unread, status, reactions, pollOptions, pollSelectableOptionsCount, isOptimistic
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        chatID = try values.decode(String.self, forKey: .chatID)
        senderID = try values.decode(String.self, forKey: .senderID)
        contactID = try values.decode(String.self, forKey: .contactID)
        contactName = try values.decode(String.self, forKey: .contactName)
        contactShort = try values.decode(String.self, forKey: .contactShort)
        timestamp = try values.decode(Date.self, forKey: .timestamp)
        fromMe = try values.decode(Bool.self, forKey: .fromMe)
        forwarded = try values.decode(Bool.self, forKey: .forwarded)
        edited = try values.decodeIfPresent(Bool.self, forKey: .edited) ?? false
        text = try values.decode(String.self, forKey: .text)
        kind = try values.decode(MessageKind.self, forKey: .kind)
        mimeType = try values.decode(String.self, forKey: .mimeType)
        fileName = try values.decode(String.self, forKey: .fileName)
        fileSize = try values.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        pageCount = try values.decodeIfPresent(Int.self, forKey: .pageCount) ?? 0
        mediaWidth = try values.decodeIfPresent(Int.self, forKey: .mediaWidth) ?? 0
        mediaHeight = try values.decodeIfPresent(Int.self, forKey: .mediaHeight) ?? 0
        unread = try values.decode(Bool.self, forKey: .unread)
        status = try values.decode(MessageStatus.self, forKey: .status)
        reactions = try values.decodeIfPresent([MessageReaction].self, forKey: .reactions) ?? []
        pollOptions = try values.decodeIfPresent([MessagePollOption].self, forKey: .pollOptions) ?? []
        pollSelectableOptionsCount = try values.decodeIfPresent(Int.self, forKey: .pollSelectableOptionsCount) ?? 0
        isOptimistic = try values.decode(Bool.self, forKey: .isOptimistic)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(chatID, forKey: .chatID)
        try values.encode(senderID, forKey: .senderID)
        try values.encode(contactID, forKey: .contactID)
        try values.encode(contactName, forKey: .contactName)
        try values.encode(contactShort, forKey: .contactShort)
        try values.encode(timestamp, forKey: .timestamp)
        try values.encode(fromMe, forKey: .fromMe)
        try values.encode(forwarded, forKey: .forwarded)
        try values.encode(edited, forKey: .edited)
        try values.encode(text, forKey: .text)
        try values.encode(kind, forKey: .kind)
        try values.encode(mimeType, forKey: .mimeType)
        try values.encode(fileName, forKey: .fileName)
        try values.encode(fileSize, forKey: .fileSize)
        try values.encode(pageCount, forKey: .pageCount)
        try values.encode(mediaWidth, forKey: .mediaWidth)
        try values.encode(mediaHeight, forKey: .mediaHeight)
        try values.encode(unread, forKey: .unread)
        try values.encode(status, forKey: .status)
        try values.encode(reactions, forKey: .reactions)
        try values.encode(pollOptions, forKey: .pollOptions)
        try values.encode(pollSelectableOptionsCount, forKey: .pollSelectableOptionsCount)
        try values.encode(isOptimistic, forKey: .isOptimistic)
    }

    public var hasAttachment: Bool {
        switch kind {
        case .image, .video, .audio, .document, .sticker: return true
        case .text, .poll, .unknown:             return false
        }
    }
}
