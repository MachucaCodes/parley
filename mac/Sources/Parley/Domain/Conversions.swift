import Foundation

// MARK: - Domain → Proto

extension MessageKind {
    public init(_ proto: Parley_MessageKind) {
        switch proto {
        case .text:     self = .text
        case .image:    self = .image
        case .video:    self = .video
        case .audio:    self = .audio
        case .document: self = .document
        case .poll:     self = .poll
        case .sticker:  self = .sticker
        // Shared contact cards have no bubble of their own yet; their text
        // is "[CONTACT] Name", which the chat-list preview recognises.
        case .contact:  self = .unknown
        case .unknown:  self = .unknown
        case .UNRECOGNIZED:
            self = .unknown
        }
    }
}

extension Chat {
    public init(_ proto: Parley_ChatProto) {
        self.init(
            id: proto.id,
            isGroup: proto.isGroup,
            name: proto.name,
            unread: Int(proto.unread),
            lastMessage: Date(timeIntervalSince1970: TimeInterval(proto.lastMessage)),
            archived: proto.archived,
            pinned: proto.pinned,
            muted: proto.muted,
            blocked: proto.blocked,
            preview: proto.hasPreview ? Message(proto.preview) : nil
        )
    }
}

extension MessageStatus {
    public init(_ proto: Parley_MessageStatus) {
        switch proto {
        case .pending:      self = .pending
        case .sent:         self = .sent
        case .delivered:    self = .delivered
        case .read:         self = .read
        case .unknown, .UNRECOGNIZED:
            self = .unknown
        }
    }
}

extension Message {
    public init(_ proto: Parley_MessageProto) {
        self.init(
            id: proto.id,
            chatID: proto.chatID,
            senderID: proto.senderID,
            contactID: proto.contactID,
            contactName: proto.contactName,
            contactShort: proto.contactShort,
            timestamp: Date(timeIntervalSince1970: TimeInterval(proto.timestamp)),
            fromMe: proto.fromMe,
            forwarded: proto.forwarded,
            edited: proto.edited,
            text: proto.text,
            kind: MessageKind(proto.kind),
            mimeType: proto.mimeType,
            fileName: proto.fileName,
            fileSize: Int64(proto.fileSize),
            pageCount: Int(proto.pageCount),
            mediaWidth: Int(proto.width),
            mediaHeight: Int(proto.height),
            unread: proto.unread,
            status: MessageStatus(proto.status),
            reactions: proto.reactions.map { MessageReaction(senderID: $0.senderID, emoji: $0.emoji) },
            pollOptions: proto.pollOptions.map {
                MessagePollOption(text: $0.text, votes: Int($0.votes), selected: $0.selected)
            },
            pollSelectableOptionsCount: Int(proto.pollSelectableOptionsCount),
            isOptimistic: false
        )
    }
}

extension PhoneStatus {
    public init(_ proto: Parley_StatusUpdate) {
        self.init(
            batteryCharge: Int(proto.batteryCharge),
            batteryLoading: proto.batteryLoading,
            batteryPowersave: proto.batteryPowersave,
            connected: proto.connected,
            lastSeen: proto.lastSeen
        )
    }
}

extension ModelDownload {
    public init(_ proto: Parley_ModelProgress) {
        self.init(
            modelName: proto.modelName,
            downloadedBytes: proto.downloadedBytes,
            totalBytes: proto.totalBytes
        )
    }
}

extension SelectIntent {
    public var asProto: Parley_SelectChat.Intent {
        switch self {
        case .probe:  return .probe
        case .commit: return .commit
        }
    }
}

// MARK: - Convenience builders for outgoing messages

extension Parley_ClientMessage {
    public static func handshake(rows: Int32, cols: Int32, version: String) -> Self {
        var h = Parley_ConnectHandshake()
        h.viewportRows = rows
        h.viewportCols = cols
        h.clientVersion = version
        var m = Self()
        m.msg = .handshake(h)
        return m
    }

    public static func selectChat(_ chatID: String, intent: SelectIntent) -> Self {
        var s = Parley_SelectChat()
        s.chatID = chatID
        s.intent = intent.asProto
        var m = Self()
        m.msg = .selectChat(s)
        return m
    }

    public static func sendText(_ chatID: String, _ text: String) -> Self {
        var s = Parley_SendText()
        s.chatID = chatID
        s.text = text
        var m = Self()
        m.msg = .sendText(s)
        return m
    }

    public static func sendMedia(_ chatID: String, path: String, kind: MediaSendKind) -> Self {
        var s = Parley_SendMedia()
        s.chatID = chatID
        s.filePath = path
        switch kind {
        case .image:    s.kind = .image
        case .video:    s.kind = .video
        case .audio:    s.kind = .audio
        case .document: s.kind = .document
        }
        var m = Self()
        m.msg = .sendMedia(s)
        return m
    }

    public static func markRead(_ chatID: String) -> Self {
        var x = Parley_MarkRead()
        x.chatID = chatID
        var m = Self()
        m.msg = .markRead(x)
        return m
    }

    public static func markUnread(_ chatID: String) -> Self {
        var x = Parley_MarkUnread()
        x.chatID = chatID
        var m = Self()
        m.msg = .markUnread(x)
        return m
    }

    public static func chatAction(
        _ chatID: String,
        _ action: Parley_ChatAction.Action,
        muteSeconds: Int64 = 0,
        path: String = ""
    ) -> Self {
        var x = Parley_ChatAction()
        x.chatID = chatID
        x.action = action
        x.muteSeconds = muteSeconds
        x.path = path
        var m = Self()
        m.msg = .chatAction(x)
        return m
    }

    public static func requestBacklog() -> Self {
        var m = Self()
        m.msg = .requestBacklog(Parley_RequestBacklog())
        return m
    }

    public static func downloadMedia(_ messageID: String) -> Self {
        var x = Parley_DownloadMedia()
        x.messageID = messageID
        var m = Self()
        m.msg = .downloadMedia(x)
        return m
    }

    public static func openMedia(_ messageID: String) -> Self {
        var x = Parley_OpenMedia()
        x.messageID = messageID
        var m = Self()
        m.msg = .openMedia(x)
        return m
    }

    public static func revoke(_ messageID: String) -> Self {
        var x = Parley_RevokeMessage()
        x.messageID = messageID
        var m = Self()
        m.msg = .revoke(x)
        return m
    }

    /// React to a message; an empty emoji removes our reaction.
    public static func prefetchChats(_ chatIDs: [String], limit: Int) -> Self {
        var x = Parley_PrefetchChats()
        x.chatIds = chatIDs
        x.limit = UInt32(limit)
        var m = Self()
        m.msg = .prefetchChats(x)
        return m
    }

    public static func sendReaction(_ messageID: String, emoji: String) -> Self {
        var x = Parley_SendReaction()
        x.messageID = messageID
        x.emoji = emoji
        var m = Self()
        m.msg = .sendReaction(x)
        return m
    }

    public static func leaveGroup() -> Self {
        var m = Self()
        m.msg = .leaveGroup(Parley_LeaveGroup())
        return m
    }

    public static func createGroup(subject: String, participants: [String]) -> Self {
        var x = Parley_CreateGroup()
        x.subject = subject
        x.participants = participants
        var m = Self()
        m.msg = .createGroup(x)
        return m
    }

    public static func groupMember(action: Parley_GroupMember.Action, participants: [String]) -> Self {
        var x = Parley_GroupMember()
        x.action = action
        x.participants = participants
        var m = Self()
        m.msg = .groupMember(x)
        return m
    }

    public static func setSubject(_ subject: String) -> Self {
        var x = Parley_SetSubject()
        x.subject = subject
        var m = Self()
        m.msg = .setSubject(x)
        return m
    }

    public static func getInfo(_ messageID: String) -> Self {
        var x = Parley_GetInfo()
        x.messageID = messageID
        var m = Self()
        m.msg = .getInfo(x)
        return m
    }

    public static func logout() -> Self {
        var m = Self()
        m.msg = .logout(Parley_LogoutRequest())
        return m
    }

    public static func disconnect() -> Self {
        var m = Self()
        m.msg = .disconnect(Parley_DisconnectRequest())
        return m
    }

    public static func forceTranslate(_ messageID: String) -> Self {
        var x = Parley_ForceTranslate()
        x.messageID = messageID
        var m = Self()
        m.msg = .forceTranslate(x)
        return m
    }

    public static func loginRequest() -> Self {
        var m = Self()
        m.msg = .login(Parley_LoginRequest())
        return m
    }
}
