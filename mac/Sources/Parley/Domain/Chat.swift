import Foundation

/// Idiomatic-Swift mirror of `ChatProto`.
public struct Chat: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var isGroup: Bool
    public var name: String
    public var unread: Int
    public var lastMessage: Date
    public var archived: Bool
    public var pinned: Bool
    /// Notifications are muted on the phone (bell-slash on the row).
    public var muted: Bool
    /// The contact is blocked (1:1 chats only).
    public var blocked: Bool
    /// The newest message, for the row's preview line. The backend sends it
    /// with every chat list, so rows show a preview before a chat is opened.
    public var preview: Message?

    public init(
        id: String,
        isGroup: Bool,
        name: String,
        unread: Int,
        lastMessage: Date,
        archived: Bool,
        pinned: Bool,
        muted: Bool = false,
        blocked: Bool = false,
        preview: Message? = nil
    ) {
        self.id = id
        self.isGroup = isGroup
        self.name = name
        self.unread = unread
        self.lastMessage = lastMessage
        self.archived = archived
        self.pinned = pinned
        self.muted = muted
        self.blocked = blocked
        self.preview = preview
    }

    private enum CodingKeys: String, CodingKey {
        case id, isGroup, name, unread, lastMessage, archived, pinned, muted, blocked, preview
    }

    /// Launch-hint files written before `muted`/`blocked`/`preview` existed still decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            isGroup: try c.decode(Bool.self, forKey: .isGroup),
            name: try c.decode(String.self, forKey: .name),
            unread: try c.decode(Int.self, forKey: .unread),
            lastMessage: try c.decode(Date.self, forKey: .lastMessage),
            archived: try c.decode(Bool.self, forKey: .archived),
            pinned: try c.decode(Bool.self, forKey: .pinned),
            muted: try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false,
            blocked: try c.decodeIfPresent(Bool.self, forKey: .blocked) ?? false,
            preview: try c.decodeIfPresent(Message.self, forKey: .preview)
        )
    }
}
