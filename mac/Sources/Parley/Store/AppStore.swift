import Foundation
import SwiftUI

/// Single source of truth for the app. Every `ServerEvent` mutates it; views
/// observe via `@Published` / `@EnvironmentObject`. See [PRD.md](PRD.md) §5.
@MainActor
public final class AppStore: ObservableObject {
    @Published public var chats: [Chat] = []
    @Published public var messagesByChat: [String: [Message]] = [:]
    @Published public private(set) var loadingChatIDs: Set<String> = []
    @Published public var selectedChatID: String?
    @Published public var selectedMessageID: String?

    @Published public var translations: [String: String] = [:]
    @Published public var transcriptions: [String: String] = [:]
    @Published public var savedFiles: [String: URL] = [:]

    @Published public var status: PhoneStatus = .init()
    @Published public var modelProgress: ModelDownload?

    @Published public var connectionState: ConnectionState = .disconnected
    @Published public var appPhase: AppPhase = .launching
    @Published public var toasts: [Toast] = []

    /// Bound to a confirmation dialog in the message thread. Set to `true`
    /// from the menu / context menu, the dialog clears it and either calls
    /// `revoke(selectedMessageID)` or cancels.
    @Published public var requestRevokeConfirmation: Bool = false

    /// Bound to the logout confirmation dialog hosted in `RootView`.
    @Published public var requestLogoutConfirmation: Bool = false

    /// In-chat search overlay state. ⌘F toggles it; entering text filters the
    /// rendered messages to those containing the query (case-insensitive).
    @Published public var inChatSearch: String = ""
    @Published public var inChatSearchVisible: Bool = false

    /// Phase 2: right-sidebar Chat Info pane. Toggled from the toolbar and
    /// the View menu. We surface basic chat metadata for 1:1, plus group
    /// editing affordances for groups (subject, members, leave).
    @Published public var chatInfoVisible: Bool = false

    /// Phase 2: ⌘N create-group sheet. Bound from `ParleyCommands`.
    @Published public var createGroupVisible: Bool = false

    /// Phase 2: when the user invokes "Get info" on a message, we send a
    /// `GetInfo` and stash the message id so the resulting `InfoText` event
    /// pops up scoped to that message instead of as a global toast.
    @Published public var pendingInfoMessageID: String?
    @Published public var infoPopover: InfoPopover?

    /// Filter state — owned by the store so it survives view re-creation.
    @Published public var filter: ChatFilter = .init()

    /// Messages we have asked the backend to revoke. Bubbles render greyed
    /// out with a "(deleted)" style until the next authoritative
    /// `ChatMessages` replaces the buffer. Mirrors PRD §4.5.
    @Published public var revokedMessageIDs: Set<String> = []

    /// Bumped by ⌘L; the sidebar observes it and moves focus into the chat
    /// search field. A token (not a Bool) so repeat presses always fire.
    @Published public var searchFocusToken: Int = 0

    /// Bumped to move keyboard focus into the message composer — the tail of
    /// the search → arrows → Enter → type flow.
    @Published public var composerFocusToken: Int = 0

    /// `true` once we've ever received a real `ChatList` from the backend
    /// since boot. Drives the welcome-screen heuristic.
    @Published public var hasReceivedChatList: Bool = false

    /// Color palette for participant avatars / sender names. The backend never
    /// emits `ColorList` today, so we ship a hardcoded fallback (PRD §4.2).
    public var palette: [String] = ColorPalette.fallback

    /// Outgoing-message dispatcher. Stored as a closure so the store stays
    /// independent of the transport layer (good for tests, mocks).
    public var sendEnvelope: (@Sendable (Parley_ClientMessage) -> Void)?

    private var selectionStartedAt: [String: ContinuousClock.Instant] = [:]
    private var selectionGeneration: [String: UUID] = [:]
    private var lastSelectionRequest: (chatID: String, intent: SelectIntent, at: ContinuousClock.Instant)?
    private var backlogStartedAt: [String: ContinuousClock.Instant] = [:]
    private var translationStartedAt: [String: ContinuousClock.Instant] = [:]

    // MARK: Instant chat switching
    //
    // Opening a chat must not wait for the backend. The newest messages of
    // the chats at the top of the list are kept in memory ahead of time:
    // first from the on-disk cache at launch, then from a backend prefetch
    // once it answers. Selecting a chat then draws straight from memory and
    // the backend's full snapshot arrives in the background.

    /// How many chats from the top of the list are kept ready.
    static let prefetchChatCount = 30
    /// How many of those also get their newest pictures prepared.
    static let thumbnailPrefetchChatCount = 20
    static let thumbnailPrefetchPerChat = 6
    /// Messages per prefetched chat. Matches `RecentMessageCache` and stays
    /// above the thread's first render window, so the later full snapshot
    /// leaves the rendered rows unchanged.
    static let prefetchTailLength = 120

    /// Chats whose full thread arrived from the backend this session. A
    /// prefetched tail never replaces one of these.
    private var fullThreadChatIDs: Set<String> = []
    /// Chats already asked for, so new chat lists don't repeat requests.
    private var prefetchRequestedChatIDs: Set<String> = []
    private var diskPrewarmStarted = false

    /// The chat most recently clicked and when. The thread view reads it to
    /// log how long that chat took to draw.
    public private(set) var lastChatClick: (chatID: String, at: ContinuousClock.Instant)?

    public init() {
        // Pre-populate from the launch-hint cache so cold launch isn't blank.
        // The first real ChatList from the backend wholesale-replaces this.
        if let hinted = LaunchHintCache.load(), !hinted.isEmpty {
            chats = hinted
            appPhase = .ready
            prewarmFromDisk()
        }
        if ProcessInfo.processInfo.arguments.contains("--bench-selection") {
            runSelectionBenchmark()
        }
    }

    /// Developer aid: launched with `--bench-selection`, the app flips
    /// between two already-read chats from the top of the list 20 times
    /// and the thread view logs how long each switch took to draw
    /// ("chat drawn ... since_click_ms"). Only read chats are used, so the
    /// benchmark never marks anything as read.
    private func runSelectionBenchmark() {
        Task { @MainActor [weak self] in
            while let self, !self.hasReceivedChatList {
                try? await Task.sleep(for: .milliseconds(250))
            }
            // Let launch-time prefetching settle first.
            try? await Task.sleep(for: .seconds(20))
            guard let self else { return }
            let unread = Set(self.chats.filter { $0.unread > 0 }.map(\.id))
            let pair = self.topChatIDs.filter { !unread.contains($0) }.prefix(2)
            guard pair.count == 2 else { return }
            let original = self.selectedChatID
            // A hidden background app is throttled by App Nap, which would
            // be measured as slow drawing.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Selection benchmark"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            Diagnostics.shared.info("bench", "selection benchmark started")
            for round in 0..<20 {
                let id = Array(pair)[round % 2]
                self.selectChat(id, intent: .probe)
                try? await Task.sleep(for: .milliseconds(1500))
            }
            if let original { self.selectChat(original, intent: .probe) }
            Diagnostics.shared.info("bench", "selection benchmark finished")
        }
    }

    /// The chats a user is most likely to open next: the top of the inbox,
    /// pinned chats first, the same order as the chat list.
    private var topChatIDs: [String] {
        let inbox = chats.filter { !$0.archived }.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            return lhs.lastMessage > rhs.lastMessage
        }
        return inbox.prefix(Self.prefetchChatCount).map(\.id)
    }

    /// Loads the cached newest messages of the top chats into memory in one
    /// batch, so the first clicks after launch draw immediately even before
    /// the backend is up.
    private func prewarmFromDisk() {
        guard !diskPrewarmStarted else { return }
        diskPrewarmStarted = true
        let ids = topChatIDs
        Task { [weak self] in
            let started = ContinuousClock.now
            var loaded: [String: [Message]] = [:]
            for id in ids {
                if let cached = await RecentMessageCache.shared.load(chatID: id), !cached.isEmpty {
                    loaded[id] = cached
                }
            }
            guard let self else { return }
            var added = 0
            for (id, messages) in loaded where self.messagesByChat[id] == nil {
                self.messagesByChat[id] = messages
                added += 1
            }
            Diagnostics.shared.info(
                "prefetch",
                "disk prewarm chats=\(added) of=\(ids.count) duration_ms=\(Self.milliseconds(since: started))"
            )
        }
    }

    /// Asks the backend for the newest messages of top chats not yet in
    /// memory from it. Cheap on the backend: it reads its own database only.
    private func prefetchTopChats(_ explicitIDs: [String]? = nil) {
        let ids = (explicitIDs ?? topChatIDs).filter {
            !fullThreadChatIDs.contains($0) && !prefetchRequestedChatIDs.contains($0)
        }
        guard !ids.isEmpty else { return }
        prefetchRequestedChatIDs.formUnion(ids)
        Diagnostics.shared.info("prefetch", "requested chats=\(ids.count)")
        sendEnvelope?(.prefetchChats(ids, limit: Self.prefetchTailLength))
    }

    private func applyPrefetchedTail(chatID: String, messages: [Parley_MessageProto]) {
        guard !fullThreadChatIDs.contains(chatID) else { return }
        let mapped = messages.map(Message.init)
        if messagesByChat[chatID] != mapped {
            messagesByChat[chatID] = mapped
            Task { await RecentMessageCache.shared.save(chatID: chatID, messages: mapped) }
        }
        if topChatIDs.prefix(Self.thumbnailPrefetchChatCount).contains(chatID) {
            let media = mapped.filter { $0.kind == .image || $0.kind == .sticker || $0.kind == .document }
            ThumbnailStore.shared.prefetch(Array(media.suffix(Self.thumbnailPrefetchPerChat).reversed()))
        }
    }

    // MARK: - Reducer

    /// Apply a backend event to the in-memory state. PRD §5.2 / §5.3 require
    /// `ChatList` and `ChatMessages` to **replace** their target wholesale; we
    /// don't merge.
    public func apply(event: Parley_ServerEvent) {
        switch event.event {
        case .none:
            return

        case .chatList(let list):
            let mapped = list.chats.map(Chat.init)
            let isFirstLiveSnapshot = !hasReceivedChatList
            let changed = chats != mapped
            if changed {
                chats = mapped
                LaunchHintCache.save(chats)
            } else {
                Diagnostics.shared.debug("chat-list", "ignored unchanged snapshot chats=\(mapped.count)")
            }
            if isFirstLiveSnapshot || changed {
                NotificationCenterAdapter.shared.setDockBadge(unreadCount: totalUnread)
            }
            // Covers both the first list and chats that later rise to the
            // top; already-requested chats are skipped.
            prewarmFromDisk()
            prefetchTopChats()
            if !hasReceivedChatList { hasReceivedChatList = true }
            // First chat list moves us out of `.launching` even before any
            // status update arrives. (PRD §7 acceptance: cold launch shows
            // chat list within ~1 s.)
            if appPhase != .ready { appPhase = .ready }

        case .chatMessages(let bundle):
            // The current backend cannot include a chat id when a thread has
            // zero messages (it derives the id from the first row). Associate
            // that valid empty response with the active selection.
            guard let chatID = bundle.chatID.isEmpty ? selectedChatID : bundle.chatID else {
                Diagnostics.shared.warning("messages", "discarded ChatMessages with no chat id and no active selection")
                return
            }
            if bundle.tailOnly {
                applyPrefetchedTail(chatID: chatID, messages: bundle.messages)
                return
            }
            fullThreadChatIDs.insert(chatID)
            let conversionStarted = ContinuousClock.now
            let mapped = bundle.messages.map(Message.init)
            let reactionCount = mapped.reduce(0) { $0 + $1.reactions.count }
            let previous = messagesByChat[chatID]
            let unchanged = previous == mapped
            // The authoritative buffer supersedes local revoke markers for
            // this chat — a successfully revoked message simply won't be in
            // it any more, so its marker has nothing left to grey out.
            if !unchanged {
                let oldIDs = Set((previous ?? []).map(\.id))
                messagesByChat[chatID] = mapped
                let newIDs = Set(mapped.map(\.id))
                let completedRevokes = oldIDs.subtracting(newIDs)
                if !completedRevokes.isEmpty {
                    revokedMessageIDs.subtract(completedRevokes)
                }
                Task { await RecentMessageCache.shared.save(chatID: chatID, messages: mapped) }
            } else {
                Diagnostics.shared.debug(
                    "messages",
                    "ignored unchanged snapshot chat=\(Diagnostics.shared.token(for: chatID)) messages=\(mapped.count)"
                )
            }
            if loadingChatIDs.contains(chatID) {
                loadingChatIDs.remove(chatID)
            }

            let conversionMS = Self.milliseconds(since: conversionStarted)
            var loggedOperation = false
            if let started = selectionStartedAt.removeValue(forKey: chatID) {
                selectionGeneration.removeValue(forKey: chatID)
                loggedOperation = true
                Diagnostics.shared.info(
                    "messages",
                    "selection completed chat=\(Diagnostics.shared.token(for: chatID)) messages=\(mapped.count) reactions=\(reactionCount) unchanged=\(unchanged) round_trip_ms=\(Self.milliseconds(since: started)) apply_ms=\(conversionMS)"
                )
            }
            if let started = backlogStartedAt.removeValue(forKey: chatID) {
                loggedOperation = true
                Diagnostics.shared.info(
                    "backlog",
                    "completed chat=\(Diagnostics.shared.token(for: chatID)) messages=\(mapped.count) reactions=\(reactionCount) unchanged=\(unchanged) duration_ms=\(Self.milliseconds(since: started)) apply_ms=\(conversionMS)"
                )
            }
            if !loggedOperation, conversionMS >= 50 {
                Diagnostics.shared.warning("messages", "slow ChatMessages apply chat=\(Diagnostics.shared.token(for: chatID)) messages=\(mapped.count) duration_ms=\(conversionMS)")
            }
        case .newMessage(let new):
            guard new.hasMessage else { return }
            let domain = Message(new.message)
            let hadThread = messagesByChat[domain.chatID] != nil
            appendOrDedupe(domain)
            // A message for a chat with nothing in memory would otherwise
            // leave a one-message thread until the chat is opened; fetch its
            // recent history so opening it is instant and complete.
            if !hadThread {
                prefetchRequestedChatIDs.remove(domain.chatID)
                prefetchTopChats([domain.chatID])
            }
            // Floats this chat to the top by bumping its lastMessage. We don't
            // wait for the next ChatList — the live re-sort matters for UX.
            if let i = chats.firstIndex(where: { $0.id == domain.chatID }) {
                chats[i].lastMessage = max(chats[i].lastMessage, domain.timestamp)
                if domain.timestamp >= (chats[i].preview?.timestamp ?? .distantPast) {
                    chats[i].preview = domain
                }
                if !domain.fromMe, domain.chatID != selectedChatID {
                    chats[i].unread += 1
                }
            }
            // Side-effects: notification + dock badge.
            if !domain.fromMe, !domain.isOptimistic {
                let chat = chats.first(where: { $0.id == domain.chatID })
                NotificationCenterAdapter.shared.notifyIfNeeded(
                    message: domain,
                    chatName: chat?.name ?? "Parley",
                    isCurrentChat: domain.chatID == selectedChatID
                )
            }
            NotificationCenterAdapter.shared.setDockBadge(unreadCount: totalUnread)

        case .newTranslation(let t):
            // Prefetching re-sends stored translations; skip unchanged ones
            // so they don't redraw the open thread for nothing.
            guard translations[t.messageID] != t.translatedText
                    || translationStartedAt[t.messageID] != nil else { return }
            translations[t.messageID] = t.translatedText
            if let started = translationStartedAt.removeValue(forKey: t.messageID) {
                Diagnostics.shared.info("translation", "manual translation completed message=\(Diagnostics.shared.token(for: t.messageID)) duration_ms=\(Self.milliseconds(since: started))")
            } else {
                Diagnostics.shared.info("translation", "automatic/cached translation delivered message=\(Diagnostics.shared.token(for: t.messageID))")
            }

        case .newTranscription(let t):
            guard transcriptions[t.messageID] != t.transcribedText else { return }
            transcriptions[t.messageID] = t.transcribedText
            Diagnostics.shared.info("transcription", "automatic/cached transcription delivered message=\(Diagnostics.shared.token(for: t.messageID))")

        case .statusUpdate(let s):
            status = PhoneStatus(s)
            if !s.connected, !hasReceivedChatList {
                appPhase = .welcome
            }

        case .errorEvent(let err):
            Diagnostics.shared.error("backend-event", "\(Self.singleLine(err.text))")
            toasts.append(.init(severity: .error, text: err.text))
            // A failure while a revoke is pending most plausibly *is* that
            // revoke failing — restore the bubbles. (PRD §4.5: "on ErrorEvent
            // show the failure and restore the bubble".)
            revokedMessageIDs.removeAll()

        case .infoText(let info):
            if let pendingID = pendingInfoMessageID {
                Diagnostics.shared.info("backend-event", "message info delivered message=\(Diagnostics.shared.token(for: pendingID))")
                infoPopover = InfoPopover(messageID: pendingID, text: info.text)
                pendingInfoMessageID = nil
            } else {
                Diagnostics.shared.info("backend-event", "\(Self.singleLine(info.text))")
                toasts.append(.init(severity: .info, text: info.text))
            }

        case .fileReady(let f):
            let url = URL(fileURLWithPath: f.filePath)
            savedFiles[f.messageID] = url
            toasts.append(.init(severity: .success, text: "Saved → \(url.lastPathComponent)"))

        case .openFile(let o):
            // Backend already invoked the OS opener; we MUST NOT also `open`
            // the file. (PRD §5.5 + `backend/server/handler.go:191-206`.)
            let url = URL(fileURLWithPath: o.filePath)
            toasts.append(.init(severity: .success, text: "Opened → \(url.lastPathComponent)"))

        case .modelProgress(let p):
            // Clear the bar once we hit 100 %.
            let dl = ModelDownload(p)
            modelProgress = (dl.totalBytes > 0 && dl.downloadedBytes >= dl.totalBytes) ? nil : dl

        case .colorList(let c):
            // Currently never emitted by the backend, but if it ever is, use
            // it. (Backend exploration §10.)
            if !c.colors.isEmpty { palette = c.colors }

        case .messageStatus(let update):
            // Tick-mark upgrade (delivered/read receipts) for our messages.
            let ids = Set(update.messageIds)
            let status = MessageStatus(update.status)
            if let i = chats.firstIndex(where: { $0.id == update.chatID }),
               let previewID = chats[i].preview?.id, ids.contains(previewID) {
                chats[i].preview?.status = status
            }
            guard var msgs = messagesByChat[update.chatID] else { return }
            for i in msgs.indices where ids.contains(msgs[i].id) {
                msgs[i].status = status
            }
            messagesByChat[update.chatID] = msgs
        }
    }

    // MARK: - Chat selection (PROBE / COMMIT)

    /// Selecting a chat. PROBE on click / arrow-key navigation, COMMIT once
    /// the user settles (Enter, double-click, focus into messages/composer,
    /// send). Backend's 3 s timer auto-promotes if we never COMMIT
    /// (`session_manager.go:75-78`). PRD §5.1.
    public func selectChat(_ chatID: String, intent: SelectIntent) {
        let now = ContinuousClock.now
        if selectedChatID != chatID {
            lastChatClick = (chatID, now)
        }
        selectedChatID = chatID
        if let lastSelectionRequest,
           lastSelectionRequest.chatID == chatID,
           lastSelectionRequest.intent == intent,
           Self.milliseconds(since: lastSelectionRequest.at) < 150 {
            Diagnostics.shared.debug("messages", "coalesced duplicate selection chat=\(Diagnostics.shared.token(for: chatID))")
            return
        }
        lastSelectionRequest = (chatID, intent, now)
        // The protocol has one current receiver. A rapid A → B selection can
        // be coalesced by the backend, so A may intentionally never receive a
        // response; cancel its UI/watchdog bookkeeping when B supersedes it.
        selectionGeneration.removeAll()
        selectionStartedAt.removeAll()
        loadingChatIDs = [chatID]
        let generation = UUID()
        selectionGeneration[chatID] = generation
        selectionStartedAt[chatID] = now
        Diagnostics.shared.info(
            "messages",
            "selection requested chat=\(Diagnostics.shared.token(for: chatID)) intent=\(intent == .commit ? "commit" : "probe") cached_in_memory=\(messagesByChat[chatID] != nil)"
        )

        if messagesByChat[chatID] == nil {
            Task { [weak self] in
                let cached = await RecentMessageCache.shared.load(chatID: chatID)
                guard let self, self.messagesByChat[chatID] == nil, let cached else { return }
                self.messagesByChat[chatID] = cached
                Diagnostics.shared.info("messages", "displayed cached thread chat=\(Diagnostics.shared.token(for: chatID)) messages=\(cached.count)")
            }
        }

        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.selectionGeneration[chatID] == generation else { return }
            Diagnostics.shared.warning("messages", "selection still waiting chat=\(Diagnostics.shared.token(for: chatID)) elapsed_ms=2000")
            try? await Task.sleep(for: .seconds(8))
            guard self.selectionGeneration[chatID] == generation else { return }
            Diagnostics.shared.error("messages", "selection stalled chat=\(Diagnostics.shared.token(for: chatID)) elapsed_ms=10000")
            Diagnostics.shared.captureBackendStacks(reason: "chat-selection-10s")
        }
        sendEnvelope?(.selectChat(chatID, intent: intent))
    }

    /// Promote the current selection to COMMIT. Called when focus moves into
    /// the message view, the composer is focused, or send fires.
    public func commitCurrentChat() {
        guard let id = selectedChatID else { return }
        sendEnvelope?(.selectChat(id, intent: .commit))
    }

    /// Move selection to the previous chat in the visible (sectioned, sorted,
    /// filtered) ordering. Wraps to the last chat. Issues a PROBE — caller
    /// promotes to COMMIT on Enter/focus-shift/send. PRD §4.10.
    /// Enter from the search field (or the chat list): settle on the
    /// highlighted chat — falling back to the first search result — clear
    /// the query, and put the cursor in the composer, ready to type.
    public func commitSearchSelection() {
        let ids = visibleSections.flatMap { $0.chats }.map(\.id)
        var target = selectedChatID
        if target == nil || !ids.contains(target!) {
            target = ids.first
        }
        guard let id = target else { return }
        selectChat(id, intent: .commit)
        filter.text = ""
        composerFocusToken += 1
    }

    /// While a search query is active, keep the highlight on a visible row —
    /// snap to the first result when the previous selection got filtered out.
    /// Spotlight-style: plain Enter then opens the top hit.
    public func ensureVisibleSelection() {
        guard !filter.text.isEmpty else { return }
        let ids = visibleSections.flatMap { $0.chats }.map(\.id)
        guard let first = ids.first else { return }
        if let sel = selectedChatID, ids.contains(sel) { return }
        selectChat(first, intent: .probe)
    }

    /// Jump to the next chat with unread messages, scanning forward from the
    /// current selection and wrapping. Mirrors the TUI's Ctrl+J.
    public func jumpToNextUnread() {
        let flat = visibleSections.flatMap { $0.chats }
        guard !flat.isEmpty else { return }
        let start = selectedChatID.flatMap { id in flat.firstIndex(where: { $0.id == id }) } ?? -1
        for offset in 1...flat.count {
            let candidate = flat[(start + offset + flat.count) % flat.count]
            if candidate.unread > 0 {
                selectChat(candidate.id, intent: .probe)
                return
            }
        }
        toasts.append(.init(severity: .info, text: "No unread chats"))
    }

    public func selectPreviousChat() {
        let flat = visibleSections.flatMap { $0.chats }
        guard !flat.isEmpty else { return }
        let target: Chat
        if let current = selectedChatID,
           let idx = flat.firstIndex(where: { $0.id == current }) {
            target = idx == 0 ? flat[flat.count - 1] : flat[idx - 1]
        } else {
            target = flat[flat.count - 1]
        }
        selectChat(target.id, intent: .probe)
    }

    /// Move selection to the next chat in the visible ordering. Wraps to the
    /// first chat.
    public func selectNextChat() {
        let flat = visibleSections.flatMap { $0.chats }
        guard !flat.isEmpty else { return }
        let target: Chat
        if let current = selectedChatID,
           let idx = flat.firstIndex(where: { $0.id == current }) {
            target = idx + 1 >= flat.count ? flat[0] : flat[idx + 1]
        } else {
            target = flat[0]
        }
        selectChat(target.id, intent: .probe)
    }

    // MARK: - Outgoing actions

    /// Send a text message. Optimistically appends a local `Message` so the UI
    /// updates immediately; dedupes when the server echoes back.
    public func sendText(_ chatID: String, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let optimistic = Message(
            id: "local-\(UUID().uuidString)",
            chatID: chatID,
            timestamp: Date(),
            fromMe: true,
            text: trimmed,
            kind: .text,
            status: .pending,
            isOptimistic: true
        )
        messagesByChat[chatID, default: []].append(optimistic)
        commitCurrentChat()
        sendEnvelope?(.sendText(chatID, trimmed))
    }

    public func sendMedia(_ chatID: String, fileURL: URL, as explicitKind: MediaSendKind? = nil) {
        let kind = explicitKind ?? MediaSendKind.infer(from: fileURL)
        let optimistic = Message(
            id: "local-\(UUID().uuidString)",
            chatID: chatID,
            timestamp: Date(),
            fromMe: true,
            text: "",
            kind: kind.asMessageKind,
            fileName: fileURL.lastPathComponent,
            status: .pending,
            isOptimistic: true
        )
        messagesByChat[chatID, default: []].append(optimistic)
        Diagnostics.shared.info(
            "media-send",
            "requested chat=\(Diagnostics.shared.token(for: chatID)) kind=\(kind.rawValue) bytes=\((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)"
        )
        commitCurrentChat()
        sendEnvelope?(.sendMedia(chatID, path: fileURL.path, kind: kind))
    }

    public func markRead(_ chatID: String) {
        if let i = chats.firstIndex(where: { $0.id == chatID }) {
            chats[i].unread = 0
        }
        sendEnvelope?(.markRead(chatID))
        NotificationCenterAdapter.shared.setDockBadge(unreadCount: totalUnread)
    }

    public func markUnread(_ chatID: String) {
        sendEnvelope?(.markUnread(chatID))
    }

    // MARK: - Chat-list context menu (WhatsApp parity)

    /// How long "Mute" silences a chat; `nil` mutes until unmuted.
    public enum MuteDuration: CaseIterable, Sendable {
        case eightHours, oneWeek, always

        public var seconds: Int64 {
            switch self {
            case .eightHours: return 8 * 3600
            case .oneWeek:    return 7 * 24 * 3600
            case .always:     return 0
            }
        }

        public var title: String {
            switch self {
            case .eightHours: return "8 hours"
            case .oneWeek:    return "1 week"
            case .always:     return "Always"
            }
        }
    }

    /// "Close Chat": deselect the open chat and its info panel.
    public func closeChat(_ chatID: String) {
        guard selectedChatID == chatID else { return }
        selectedChatID = nil
        selectedMessageID = nil
        chatInfoVisible = false
    }

    /// "Contact info" / "Group info": open the chat with its info panel.
    public func showChatInfo(_ chatID: String) {
        if selectedChatID != chatID {
            selectChat(chatID, intent: .commit)
        }
        chatInfoVisible = true
    }

    public func setArchived(_ chatID: String, _ archived: Bool) {
        updateChat(chatID) {
            $0.archived = archived
            if archived { $0.pinned = false }
        }
        sendEnvelope?(.chatAction(chatID, archived ? .archive : .unarchive))
    }

    public func setPinned(_ chatID: String, _ pinned: Bool) {
        updateChat(chatID) { $0.pinned = pinned }
        sendEnvelope?(.chatAction(chatID, pinned ? .pin : .unpin))
    }

    public func mute(_ chatID: String, for duration: MuteDuration) {
        updateChat(chatID) { $0.muted = true }
        sendEnvelope?(.chatAction(chatID, .mute, muteSeconds: duration.seconds))
    }

    public func unmute(_ chatID: String) {
        updateChat(chatID) { $0.muted = false }
        sendEnvelope?(.chatAction(chatID, .unmute))
    }

    public func setBlocked(_ chatID: String, _ blocked: Bool) {
        updateChat(chatID) { $0.blocked = blocked }
        sendEnvelope?(.chatAction(chatID, blocked ? .block : .unblock))
    }

    /// "Clear chat": delete the messages, keep the chat in the list.
    public func clearChat(_ chatID: String) {
        messagesByChat[chatID] = []
        fullThreadChatIDs.insert(chatID)
        updateChat(chatID) {
            $0.preview = nil
            $0.unread = 0
        }
        Task { await RecentMessageCache.shared.save(chatID: chatID, messages: []) }
        sendEnvelope?(.chatAction(chatID, .clear))
    }

    /// "Delete chat": remove the chat and its messages.
    public func deleteChat(_ chatID: String) {
        closeChat(chatID)
        chats.removeAll { $0.id == chatID }
        messagesByChat.removeValue(forKey: chatID)
        Task { await RecentMessageCache.shared.save(chatID: chatID, messages: []) }
        NotificationCenterAdapter.shared.setDockBadge(unreadCount: totalUnread)
        sendEnvelope?(.chatAction(chatID, .delete))
    }

    /// "Export chat": the backend writes the whole stored history as text.
    public func exportChat(_ chatID: String, to url: URL) {
        sendEnvelope?(.chatAction(chatID, .export, path: url.path))
    }

    /// "Exit group" for any group in the list, not just the open one.
    public func exitGroup(_ chatID: String) {
        sendEnvelope?(.chatAction(chatID, .leaveGroup))
    }

    private func updateChat(_ chatID: String, _ change: (inout Chat) -> Void) {
        guard let i = chats.firstIndex(where: { $0.id == chatID }) else { return }
        change(&chats[i])
    }

    public func requestBacklog() {
        guard let chatID = selectedChatID else { return }
        guard backlogStartedAt[chatID] == nil else {
            Diagnostics.shared.debug("backlog", "ignored duplicate request chat=\(Diagnostics.shared.token(for: chatID))")
            return
        }
        backlogStartedAt[chatID] = .now
        Diagnostics.shared.info("backlog", "requested chat=\(Diagnostics.shared.token(for: chatID))")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.backlogStartedAt[chatID] != nil else { return }
            Diagnostics.shared.warning("backlog", "still running chat=\(Diagnostics.shared.token(for: chatID)) elapsed_ms=3000")
            try? await Task.sleep(for: .seconds(9))
            guard self.backlogStartedAt[chatID] != nil else { return }
            Diagnostics.shared.error("backlog", "stalled chat=\(Diagnostics.shared.token(for: chatID)) elapsed_ms=12000")
            Diagnostics.shared.captureBackendStacks(reason: "backlog-12s")
        }
        sendEnvelope?(.requestBacklog())
    }

    public func downloadMedia(_ messageID: String) {
        sendEnvelope?(.downloadMedia(messageID))
    }

    public func openMedia(_ messageID: String) {
        if let chatID = selectedChatID,
           let message = messagesByChat[chatID]?.first(where: { $0.id == messageID }) {
            let label = message.fileName.isEmpty ? "attachment" : message.fileName
            toasts.append(.init(severity: .info, text: "Downloading \(label)…"))
        }
        sendEnvelope?(.openMedia(messageID))
    }

    /// Hard logout — clears local state and asks the backend to drop the
    /// pairing. The backend will eventually push a `StatusUpdate(connected:
    /// false)` followed by a fresh login flow.
    public func logout() {
        sendEnvelope?(.logout())
        chats.removeAll()
        messagesByChat.removeAll()
        translations.removeAll()
        transcriptions.removeAll()
        savedFiles.removeAll()
        revokedMessageIDs.removeAll()
        selectedChatID = nil
        selectedMessageID = nil
        hasReceivedChatList = false
        appPhase = .welcome
        fullThreadChatIDs.removeAll()
        prefetchRequestedChatIDs.removeAll()
        diskPrewarmStarted = false
        Task { await RecentMessageCache.shared.clear() }
    }

    /// Our own reactions are stored under this sender id, matching the
    /// backend's convention.
    public static let selfReactionSenderID = "me"

    /// React to a message as this account (WhatsApp allows one reaction per
    /// person, so this replaces any previous one); an empty emoji removes it.
    /// Applied locally at once; the backend's next screen push confirms it.
    public func react(to messageID: String, chatID: String, emoji: String) {
        if var msgs = messagesByChat[chatID], let i = msgs.firstIndex(where: { $0.id == messageID }) {
            msgs[i].reactions.removeAll { $0.senderID == Self.selfReactionSenderID }
            if !emoji.isEmpty {
                msgs[i].reactions.append(MessageReaction(senderID: Self.selfReactionSenderID, emoji: emoji))
            }
            messagesByChat[chatID] = msgs
        }
        sendEnvelope?(.sendReaction(messageID, emoji: emoji))
    }

    /// Best display name for a reaction's sender: "You", a known chat or
    /// contact name, the name on one of their messages here, else the number.
    public func reactorName(_ senderID: String, inChat chatID: String) -> String {
        if senderID == Self.selfReactionSenderID { return "You" }
        if let chat = chats.first(where: { $0.id == senderID }), !chat.name.isEmpty {
            return chat.name
        }
        if let msg = messagesByChat[chatID]?.last(where: {
            ($0.senderID == senderID || $0.contactID == senderID) && !$0.contactName.isEmpty
        }) {
            return msg.contactName
        }
        let user = senderID.split(separator: "@").first.map(String.init) ?? senderID
        return user.allSatisfy(\.isNumber) ? "+" + user : user
    }

    public func revoke(_ messageID: String) {
        revokedMessageIDs.insert(messageID)
        toasts.append(.init(severity: .info, text: "Deleting…"))
        sendEnvelope?(.revoke(messageID))
    }

    /// Manual "translate this anyway" — bypasses the backend's per-message
    /// translation classifier. Mirrors the TUI's `t` shortcut
    /// (`tui/src/main.rs:643-650`); the server answers with `NewTranslation`.
    public func forceTranslate(_ messageID: String) {
        toasts.append(.init(severity: .info, text: "Translating…"))
        translationStartedAt[messageID] = .now
        Diagnostics.shared.info("translation", "manual translation requested message=\(Diagnostics.shared.token(for: messageID))")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.translationStartedAt[messageID] != nil else { return }
            Diagnostics.shared.warning("translation", "manual translation still running message=\(Diagnostics.shared.token(for: messageID)) elapsed_ms=5000")
            try? await Task.sleep(for: .seconds(25))
            guard self.translationStartedAt[messageID] != nil else { return }
            Diagnostics.shared.error("translation", "manual translation stalled message=\(Diagnostics.shared.token(for: messageID)) elapsed_ms=30000")
            Diagnostics.shared.captureBackendStacks(reason: "translation-30s")
        }
        sendEnvelope?(.forceTranslate(messageID))
    }

    /// Disconnect from WhatsApp without dropping the pairing — the TUI's
    /// `/disconnect`. `logout()` is the destructive variant.
    public func disconnect() {
        sendEnvelope?(.disconnect())
    }

    /// Ask the backend to (re)connect to WhatsApp — the TUI's `/login` /
    /// `/connect`. Safe to send while already connected.
    public func connectPhone() {
        sendEnvelope?(.loginRequest())
    }

    public func leaveCurrentGroup() {
        sendEnvelope?(.leaveGroup())
    }

    /// Phase 2 — group editing. The backend applies the action against the
    /// **currently selected** chat, mirroring the Rust TUI's session model.
    public func setGroupSubject(_ subject: String) {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sendEnvelope?(.setSubject(trimmed))
    }

    public func groupMember(_ action: Parley_GroupMember.Action, participants: [String]) {
        let cleaned = participants
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        sendEnvelope?(.groupMember(action: action, participants: cleaned))
    }

    public func createGroup(subject: String, participants: [String]) {
        let trimmedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = participants
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !trimmedSubject.isEmpty, !cleaned.isEmpty else { return }
        sendEnvelope?(.createGroup(subject: trimmedSubject, participants: cleaned))
    }

    /// Phase 2 — "Get info" on a message. Captures the `messageID` so the
    /// next `InfoText` we receive renders as a scoped popover instead of a
    /// global toast.
    public func requestInfo(for messageID: String) {
        pendingInfoMessageID = messageID
        sendEnvelope?(.getInfo(messageID))
    }

    // MARK: - Toast lifecycle

    /// 3-second auto-dismiss timer per toast. Call from a timer publisher in
    /// the overlay view; here so view code stays passive.
    public func dismissToast(id: UUID) {
        toasts.removeAll { $0.id == id }
    }

    // MARK: - Optimistic-send dedupe

    /// Append a server-echoed message, replacing any matching local
    /// optimistic placeholder within the last 10 seconds.
    private func appendOrDedupe(_ incoming: Message) {
        guard incoming.fromMe, !incoming.isOptimistic else {
            messagesByChat[incoming.chatID, default: []].append(incoming)
            return
        }
        let cutoff = incoming.timestamp.addingTimeInterval(-10)
        if var list = messagesByChat[incoming.chatID],
           let i = list.lastIndex(where: { msg in
               msg.isOptimistic
               && msg.fromMe
               && msg.kind == incoming.kind
               && msg.text == incoming.text
               && msg.timestamp >= cutoff
           }) {
            list[i] = incoming
            messagesByChat[incoming.chatID] = list
        } else {
            messagesByChat[incoming.chatID, default: []].append(incoming)
        }
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }

    private static func singleLine(_ text: String) -> String {
        String(text.replacingOccurrences(of: "\n", with: " ").prefix(500))
    }
}

/// Lightweight payload for the per-message "Get info" popover. Stored on
/// `AppStore` so the message bubble can bind to it via `.popover`.
public struct InfoPopover: Identifiable, Equatable, Sendable {
    public var id: String { messageID }
    public let messageID: String
    public let text: String

    public init(messageID: String, text: String) {
        self.messageID = messageID
        self.text = text
    }
}

public struct ChatFilter: Sendable, Equatable {
    public var text: String = ""
    public var unreadOnly: Bool = false
    public var archivedExpanded: Bool = false

    public init() {}

    public var hasText: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
}
