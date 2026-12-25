// Run with `swift test` from a machine that has the Swift Testing framework
// available — i.e. one with full Xcode installed (Command Line Tools alone
// don't ship Testing or XCTest). The `swift build` workflow used to build the
// main app does not require the testing framework.
import Foundation
import Combine
import AppKit
import Testing
@testable import Parley

@MainActor
struct AppStoreTests {
    // MARK: ChatList replace-don't-merge

    @Test func chatListReplacesWholesale() {
        let store = AppStore()
        store.chats = [makeChat(id: "old-1", name: "Stale")]

        var event = Parley_ServerEvent()
        var list = Parley_ChatList()
        list.chats = [
            makeProtoChat(id: "a", name: "Alice", lastMessage: 100, unread: 0),
            makeProtoChat(id: "b", name: "Bob",   lastMessage: 200, unread: 3),
        ]
        event.event = .chatList(list)

        store.apply(event: event)

        #expect(store.chats.map(\.id) == ["a", "b"])
        #expect(!store.chats.contains(where: { $0.id == "old-1" }))
        #expect(store.appPhase == .ready)
        #expect(store.hasReceivedChatList)
    }

    // MARK: ChatMessages replace-don't-merge

    @Test func chatMessagesReplacesWholesale() {
        let store = AppStore()
        store.messagesByChat["a"] = [makeMessage(id: "m-old", chatID: "a", text: "stale")]

        var event = Parley_ServerEvent()
        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "hi")]
        event.event = .chatMessages(bundle)

        store.apply(event: event)

        #expect(store.messagesByChat["a"]?.map(\.id) == ["m1"])
    }

    @Test func prefetchedTailFillsAnUnopenedChat() {
        let store = AppStore()
        var event = Parley_ServerEvent()
        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.tailOnly = true
        bundle.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "hi")]
        event.event = .chatMessages(bundle)

        store.apply(event: event)

        #expect(store.messagesByChat["a"]?.map(\.id) == ["m1"])
    }

    @Test func prefetchedTailNeverReplacesAFullThread() {
        let store = AppStore()
        var full = Parley_ChatMessages()
        full.chatID = "a"
        full.messages = [
            makeProtoMessage(id: "m0", chatID: "a", text: "older"),
            makeProtoMessage(id: "m1", chatID: "a", text: "hi"),
        ]
        var fullEvent = Parley_ServerEvent()
        fullEvent.event = .chatMessages(full)
        store.apply(event: fullEvent)

        var tail = Parley_ChatMessages()
        tail.chatID = "a"
        tail.tailOnly = true
        tail.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "hi")]
        var tailEvent = Parley_ServerEvent()
        tailEvent.event = .chatMessages(tail)
        store.apply(event: tailEvent)

        #expect(store.messagesByChat["a"]?.map(\.id) == ["m0", "m1"])
    }

    @Test func unchangedChatListDoesNotPublishAgain() {
        let store = AppStore()
        var event = Parley_ServerEvent()
        var list = Parley_ChatList()
        list.chats = [makeProtoChat(id: "a", name: "Alice", lastMessage: 100)]
        event.event = .chatList(list)
        store.apply(event: event)

        var publications = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        store.apply(event: event)

        #expect(publications == 0)
        withExtendedLifetime(subscription) {}
    }

    @Test func unchangedChatMessagesDoNotPublishAgain() {
        let store = AppStore()
        var event = Parley_ServerEvent()
        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "same")]
        event.event = .chatMessages(bundle)
        store.apply(event: event)

        var publications = 0
        let subscription = store.objectWillChange.sink { publications += 1 }
        store.apply(event: event)

        #expect(publications == 0)
        withExtendedLifetime(subscription) {}
    }

    @Test func selectedChatShowsLoadingUntilMessagesArrive() {
        let store = AppStore()
        store.sendEnvelope = { _ in }

        store.selectChat("a", intent: .probe)
        #expect(store.loadingChatIDs.contains("a"))

        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "ready")]
        var event = Parley_ServerEvent()
        event.event = .chatMessages(bundle)
        store.apply(event: event)

        #expect(!store.loadingChatIDs.contains("a"))
        #expect(store.messagesByChat["a"]?.first?.text == "ready")
    }

    @Test func emptyThreadResponseUsesActiveChatID() {
        let store = AppStore()
        store.sendEnvelope = { _ in }
        store.messagesByChat["a"] = [makeMessage(id: "stale", chatID: "a", text: "cached")]
        store.selectChat("a", intent: .probe)

        // The backend currently derives ChatMessages.chat_id from its first
        // row, so an authoritative empty thread arrives without one.
        var event = Parley_ServerEvent()
        event.event = .chatMessages(Parley_ChatMessages())
        store.apply(event: event)

        #expect(store.messagesByChat["a"] == [])
        #expect(!store.loadingChatIDs.contains("a"))
    }

    // MARK: NewMessage append + reorder

    @Test func newMessageAppendsAndBumpsChat() {
        let store = AppStore()
        store.chats = [
            makeChat(id: "a", name: "Alice", lastMessage: Date(timeIntervalSince1970: 100)),
            makeChat(id: "b", name: "Bob",   lastMessage: Date(timeIntervalSince1970: 200)),
        ]

        var event = Parley_ServerEvent()
        var new = Parley_NewMessage()
        new.message = makeProtoMessage(id: "m1", chatID: "a", text: "hi", timestamp: 999, fromMe: false)
        event.event = .newMessage(new)

        store.apply(event: event)

        #expect(store.messagesByChat["a"]?.map(\.id) == ["m1"])
        #expect(store.chats.first(where: { $0.id == "a" })?.unread == 1)
    }

    // MARK: Optimistic-send dedupe

    @Test func optimisticSendIsReplacedByServerEcho() {
        let store = AppStore()
        store.chats = [makeChat(id: "a", name: "Alice", lastMessage: Date())]
        var sentEnvelopes: [Parley_ClientMessage] = []
        store.sendEnvelope = { sentEnvelopes.append($0) }

        store.sendText("a", "hello")
        #expect(store.messagesByChat["a"]?.count == 1)
        #expect(store.messagesByChat["a"]?.first?.isOptimistic == true)

        var echo = Parley_NewMessage()
        echo.message = makeProtoMessage(id: "real-1", chatID: "a", text: "hello", timestamp: Int64(Date().timeIntervalSince1970), fromMe: true)
        var event = Parley_ServerEvent()
        event.event = .newMessage(echo)
        store.apply(event: event)

        #expect(store.messagesByChat["a"]?.count == 1)
        #expect(store.messagesByChat["a"]?.first?.id == "real-1")
        #expect(store.messagesByChat["a"]?.first?.isOptimistic == false)
    }

    // MARK: OpenFile / FileReady semantics

    @Test func fileReadyShowsSavedToast() {
        let store = AppStore()
        var event = Parley_ServerEvent()
        var f = Parley_FileReady()
        f.messageID = "m1"
        f.filePath = "/tmp/x.png"
        event.event = .fileReady(f)
        store.apply(event: event)

        #expect(store.savedFiles["m1"]?.path == "/tmp/x.png")
        #expect(store.toasts.count == 1)
        #expect(store.toasts.first?.severity == .success)
        #expect(store.toasts.first?.text.hasPrefix("Saved") == true)
    }

    @Test func openFileNeverInvokesOSOpener() {
        let store = AppStore()
        var event = Parley_ServerEvent()
        var o = Parley_OpenFileRequest()
        o.filePath = "/tmp/x.png"
        event.event = .openFile(o)
        store.apply(event: event)

        #expect(store.toasts.count == 1)
        #expect(store.toasts.first?.severity == .success)
        #expect(store.toasts.first?.text.hasPrefix("Opened") == true)
    }

    // MARK: Sort & filter

    @Test func sortByLastMessageRegardlessOfUnreadState() {
        let store = AppStore()
        store.chats = [
            makeChat(id: "a", name: "Alice", lastMessage: Date(timeIntervalSince1970: 300), unread: 0),
            makeChat(id: "b", name: "Bob",   lastMessage: Date(timeIntervalSince1970: 200), unread: 5),
            makeChat(id: "c", name: "Carol", lastMessage: Date(timeIntervalSince1970: 400), unread: 2),
        ]

        let inbox = store.visibleSections.first(where: { $0.id == .inbox })?.chats.map(\.id)
        #expect(inbox == ["c", "a", "b"])
    }

    @Test func textFilterDissolvesArchivedBoundary() {
        let store = AppStore()
        store.chats = [
            makeChat(id: "a", name: "Alice in Wonderland", archived: false),
            makeChat(id: "b", name: "Alice from Archive",  archived: true),
        ]
        store.filter.text = "Alice"

        let sections = store.visibleSections
        #expect(sections.count == 1)
        #expect(sections.first?.id == .all)
        #expect(Set(sections.first?.chats.map(\.id) ?? []) == Set(["a", "b"]))
    }

    @Test func unreadOnlyKeepsFolderBoundary() {
        let store = AppStore()
        store.chats = [
            makeChat(id: "a", name: "Alice", archived: false, unread: 1),
            makeChat(id: "b", name: "Bob",   archived: true,  unread: 1),
            makeChat(id: "c", name: "Carol", archived: false, unread: 0),
        ]
        store.filter.unreadOnly = true
        let sections = store.visibleSections
        #expect(sections.first(where: { $0.id == .inbox })?.chats.map(\.id) == ["a"])
        #expect(sections.first(where: { $0.id == .archived })?.chats.map(\.id) == ["b"])
    }

    // MARK: Revoke markers

    @Test func revokeMarksMessageAndShowsToast() {
        let store = AppStore()
        store.sendEnvelope = { _ in }
        store.messagesByChat["a"] = [makeMessage(id: "m1", chatID: "a", text: "hi")]

        store.revoke("m1")

        #expect(store.revokedMessageIDs.contains("m1"))
        #expect(store.toasts.contains(where: { $0.text == "Deleting…" }))
    }

    @Test func chatMessagesDropsMarkerWhenMessageVanishes() {
        let store = AppStore()
        store.messagesByChat["a"] = [
            makeMessage(id: "m1", chatID: "a", text: "hi"),
            makeMessage(id: "m2", chatID: "a", text: "yo"),
        ]
        store.revokedMessageIDs = ["m1"]

        // Authoritative buffer arrives without m1 → revoke succeeded, the
        // marker has nothing left to grey out.
        var event = Parley_ServerEvent()
        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.messages = [makeProtoMessage(id: "m2", chatID: "a", text: "yo")]
        event.event = .chatMessages(bundle)
        store.apply(event: event)

        #expect(!store.revokedMessageIDs.contains("m1"))
    }

    @Test func chatMessagesKeepsMarkerWhileRevokeInFlight() {
        let store = AppStore()
        store.messagesByChat["a"] = [makeMessage(id: "m1", chatID: "a", text: "hi")]
        store.revokedMessageIDs = ["m1"]

        // Buffer still contains m1 → revoke hasn't landed yet, keep greying.
        var event = Parley_ServerEvent()
        var bundle = Parley_ChatMessages()
        bundle.chatID = "a"
        bundle.messages = [makeProtoMessage(id: "m1", chatID: "a", text: "hi")]
        event.event = .chatMessages(bundle)
        store.apply(event: event)

        #expect(store.revokedMessageIDs.contains("m1"))
    }

    @Test func errorEventRestoresRevokedBubbles() {
        let store = AppStore()
        store.revokedMessageIDs = ["m1"]

        var event = Parley_ServerEvent()
        var err = Parley_ErrorEvent()
        err.text = "revoke failed"
        event.event = .errorEvent(err)
        store.apply(event: event)

        #expect(store.revokedMessageIDs.isEmpty)
        #expect(store.toasts.contains(where: { $0.severity == .error }))
    }

    // MARK: Transcript formatting

    @Test func transcriptSplitsLongProseIntoParagraphs() {
        let sentence = "This is a fairly ordinary sentence that carries the paragraph forward. "
        let text = String(repeating: sentence, count: 12)
        let paras = TranscriptFormatting.paragraphs(text)
        #expect(paras.count > 1)
        // No content lost.
        #expect(paras.joined(separator: " ").count >= text.trimmingCharacters(in: .whitespaces).count - paras.count)
    }

    @Test func transcriptRespectsExistingLineBreaks() {
        let paras = TranscriptFormatting.paragraphs("First block.\nSecond block.")
        #expect(paras == ["First block.", "Second block."])
    }

    @Test func transcriptShortTextStaysSingleParagraph() {
        #expect(TranscriptFormatting.paragraphs("Just one short line.") == ["Just one short line."])
        #expect(TranscriptFormatting.paragraphs("   ") == [])
    }

    // MARK: Placeholder captions

    @Test func placeholderCaptionsAreDetected() {
        #expect(MessageBubble.isPlaceholderCaption("[IMAGE]"))
        #expect(MessageBubble.isPlaceholderCaption(" [VIDEO] "))
        #expect(!MessageBubble.isPlaceholderCaption("Look at this [IMAGE]"))
        #expect(!MessageBubble.isPlaceholderCaption("holiday photo"))
    }

    @Test func documentCaptionDropsTransportTagAndRepeatedFilename() {
        let filename = "Consent_Form_filled.pdf"
        let text = "[DOCUMENT] \(filename) pdf filled in (used ChatGPT to do it)"
        #expect(MessageBubble.strippedDocumentCaption(text, fileName: filename) == "pdf filled in (used ChatGPT to do it)")
        #expect(MessageBubble.strippedDocumentCaption("[DOCUMENT] \(filename)", fileName: filename).isEmpty)
    }

    @Test func mediaPreviewUsesAConcreteAspectFittedSize() {
        let portrait = MediaThumbnail.previewSize(for: CGSize(width: 3_000, height: 4_000))
        #expect(portrait == CGSize(width: 315, height: 420))

        let landscape = MediaThumbnail.previewSize(for: CGSize(width: 4_000, height: 3_000))
        #expect(landscape == CGSize(width: 340, height: 255))
    }

    // MARK: Interface zoom

    @Test func interfaceZoomUsesBrowserStyleStepsAndBounds() {
        #expect(InterfaceZoom.percentage(for: 0) == 100)
        #expect(InterfaceZoom.percentage(for: 1) == 110)
        #expect(InterfaceZoom.percentage(for: -1) == 91)
        #expect(InterfaceZoom.clamped(-100) == InterfaceZoom.minimumLevel)
        #expect(InterfaceZoom.clamped(100) == InterfaceZoom.maximumLevel)
    }

    // MARK: Message render window

    @Test func messageWindowKeepsOnlyNewestValues() {
        let values = Array(0..<3_260)
        let visible = ThreadScrollView.visibleTail(of: values, limit: 200)

        #expect(visible.count == 200)
        #expect(visible.first == 3_060)
        #expect(visible.last == 3_259)
    }

    @Test func messageWindowKeepsShortThreadsWhole() {
        #expect(ThreadScrollView.visibleTail(of: [1, 2, 3], limit: 200) == [1, 2, 3])
        #expect(ThreadScrollView.visibleTail(of: [1, 2, 3], limit: 0).isEmpty)
    }

    // MARK: Composer image paste

    @Test func composerRecognizesAnImagePasteboardItem() {
        let pasteboard = NSPasteboard(name: .init("Parley-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let image = NSImage(size: NSSize(width: 24, height: 12))

        #expect(pasteboard.writeObjects([image]))
        #expect(ComposerPasteTextView.image(from: pasteboard)?.size == image.size)
    }

    @Test func composerDoesNotTreatTextAsAnImage() {
        let pasteboard = NSPasteboard(name: .init("Parley-tests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("ordinary text", forType: .string)

        #expect(ComposerPasteTextView.image(from: pasteboard) == nil)
    }

    @Test func explicitImageSendOverridesFilenameInference() throws {
        let store = AppStore()
        var sent: Parley_ClientMessage?
        store.sendEnvelope = { sent = $0 }
        let extensionlessURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-image")

        store.sendMedia("chat", fileURL: extensionlessURL, as: .image)

        let envelope = try #require(sent)
        guard case .sendMedia(let media)? = envelope.msg else {
            Issue.record("expected SendMedia envelope")
            return
        }
        #expect(media.kind == .image)
        #expect(store.messagesByChat["chat"]?.last?.kind == .image)
    }

    // MARK: helpers

    private func makeChat(
        id: String,
        name: String,
        lastMessage: Date = Date(),
        archived: Bool = false,
        unread: Int = 0,
        pinned: Bool = false
    ) -> Chat {
        Chat(id: id, isGroup: false, name: name, unread: unread, lastMessage: lastMessage, archived: archived, pinned: pinned)
    }

    private func makeProtoChat(
        id: String,
        name: String,
        lastMessage: Int64 = 0,
        unread: Int32 = 0,
        archived: Bool = false,
        pinned: Bool = false
    ) -> Parley_ChatProto {
        var c = Parley_ChatProto()
        c.id = id
        c.name = name
        c.lastMessage = lastMessage
        c.unread = unread
        c.archived = archived
        c.pinned = pinned
        return c
    }

    @Test func protoMessageMapsReactions() {
        var protoMessage = makeProtoMessage(id: "m1", chatID: "a", text: "hello")
        var reaction = Parley_ReactionProto()
        reaction.senderID = "alice@s.whatsapp.net"
        reaction.emoji = "👍"
        protoMessage.reactions = [reaction]

        let message = Message(protoMessage)
        #expect(message.reactions == [MessageReaction(senderID: "alice@s.whatsapp.net", emoji: "👍")])
    }

    @Test func protoMessageMapsPollOptions() {
        var protoMessage = makeProtoMessage(id: "poll", chatID: "a", text: "Choose")
        protoMessage.kind = .poll
        var option = Parley_PollOptionProto()
        option.text = "Option A"
        option.votes = 2
        option.selected = true
        protoMessage.pollOptions = [option]
        protoMessage.pollSelectableOptionsCount = 1

        let message = Message(protoMessage)
        #expect(message.kind == .poll)
        #expect(message.pollOptions == [MessagePollOption(text: "Option A", votes: 2, selected: true)])
        #expect(message.pollSelectableOptionsCount == 1)
    }

    @Test func protoMessageMapsDocumentMetadata() {
        var protoMessage = makeProtoMessage(id: "document", chatID: "a", text: "[DOCUMENT] form.pdf")
        protoMessage.kind = .document
        protoMessage.fileName = "form.pdf"
        protoMessage.mimeType = "application/pdf"
        protoMessage.fileSize = 851_968
        protoMessage.pageCount = 5

        let message = Message(protoMessage)
        #expect(message.fileSize == 851_968)
        #expect(message.pageCount == 5)
    }

    @Test func messageDecodesLegacyCacheWithoutReactions() throws {
        let original = makeMessage(id: "m1", chatID: "a", text: "hello")
        let encoded = try JSONEncoder().encode(original)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "reactions")
        object.removeValue(forKey: "pollOptions")
        object.removeValue(forKey: "pollSelectableOptionsCount")
        object.removeValue(forKey: "fileSize")
        object.removeValue(forKey: "pageCount")
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(Message.self, from: legacy)
        #expect(decoded.reactions.isEmpty)
        #expect(decoded.pollOptions.isEmpty)
        #expect(decoded.fileSize == 0)
        #expect(decoded.pageCount == 0)
        #expect(decoded.id == original.id)
    }

    private func makeMessage(id: String, chatID: String, text: String) -> Message {
        Message(id: id, chatID: chatID, timestamp: Date(), fromMe: false, text: text, kind: .text)
    }

    private func makeProtoMessage(
        id: String,
        chatID: String,
        text: String,
        timestamp: Int64 = 0,
        fromMe: Bool = false
    ) -> Parley_MessageProto {
        var m = Parley_MessageProto()
        m.id = id
        m.chatID = chatID
        m.text = text
        m.timestamp = timestamp
        m.fromMe = fromMe
        m.kind = .text
        return m
    }
}

extension AppStoreTests {
    // Run-on speech (comma-spliced, no sentence punctuation) must still
    // split — Spanish voice transcripts arrive this way routinely.
    @Test func transcriptSplitsCommaSplicedRunOn() {
        let clause = "entonces digamos que el agua se rebalse y caiga toda la basura ahí"
        let text = Array(repeating: clause, count: 18).joined(separator: ", ")
        let paras = TranscriptFormatting.paragraphs(text)
        #expect(paras.count > 1)
        #expect(paras.allSatisfy { $0.count <= 450 })
        #expect(paras.allSatisfy { !$0.hasSuffix(",") })
        // No content lost (separators aside).
        let wordsIn = text.split(separator: " ").count
        let wordsOut = paras.joined(separator: " ").split(separator: " ").count
        #expect(wordsIn == wordsOut)
    }

    @Test func transcriptWordWrapsCommalessWall() {
        let text = Array(repeating: "palabra", count: 200).joined(separator: " ")
        let paras = TranscriptFormatting.paragraphs(text)
        #expect(paras.count > 1)
        #expect(paras.allSatisfy { $0.count <= 450 })
    }

    @Test func transcriptMergesLoneStubs() {
        let paras = TranscriptFormatting.paragraphs(
            Array(repeating: "una frase con varias palabras aquí", count: 16).joined(separator: ", ") + ", fin"
        )
        #expect(paras.allSatisfy { $0.count >= 80 })
    }
}
