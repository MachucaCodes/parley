import SwiftUI

/// The right-hand pane: header, a scrolling list of message bubbles with day
/// separators, and a placeholder composer slot at the bottom.
///
/// Scrolling rules (PRD §4.6):
/// - Auto-scroll to the latest message only when the user is already pinned
///   to the bottom — preserve their reading position otherwise.
/// - Show a "↓ N new messages" pill when new messages arrive while the user
///   is scrolled up.
/// - Trigger `RequestBacklog` when the user scrolls within ~5 rows of the top.
struct MessageThreadView: View {
    @EnvironmentObject private var store: AppStore
    @FocusState private var threadFocused: Bool

    var body: some View {
        if let chatID = store.selectedChatID,
           let chat = store.chats.first(where: { $0.id == chatID }) {
            chatThread(chat)
                .focused($threadFocused)
                .onChange(of: threadFocused) { _, focused in
                    if focused { store.commitCurrentChat() }
                }
                .confirmationDialog(
                    "Delete this message for everyone?",
                    isPresented: $store.requestRevokeConfirmation
                ) {
                    Button("Delete for Everyone", role: .destructive) {
                        if let id = store.selectedMessageID {
                            store.revoke(id)
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
        } else {
            emptyState
        }
    }

    // MARK: - States

    private var emptyState: some View {
        VStack {
            Image(systemName: "message")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Select a chat to start messaging")
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func chatThread(_ chat: Chat) -> some View {
        VStack(spacing: 0) {
            ChatHeader(chat: chat)
            Divider()
            if store.inChatSearchVisible {
                InChatSearchBar()
                Divider()
            }
            // See FillSpaceLayout: the stack would otherwise ask the scroll
            // view how tall it wants to be, laying out every row an extra time.
            FillSpaceLayout { ThreadScrollView(chat: chat).id(chat.id) }
            Divider()
            ComposerView(chat: chat)
        }
    }
}

private struct InChatSearchBar: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        HStack(spacing: 8) {
            SearchField(
                placeholder: "Find in conversation",
                text: $store.inChatSearch,
                onCancelWhenEmpty: { store.inChatSearchVisible = false },
                focusOnAppear: true
            )
            Button {
                store.inChatSearch = ""
                store.inChatSearchVisible = false
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .padding(8)
        .background(Color.secondary.opacity(0.05))
    }
}

struct ThreadScrollView: View {
    // Keep this below RecentMessageCache's 120-row tail. When the full
    // backend snapshot replaces that cache, the initially rendered IDs then
    // remain identical instead of asking SwiftUI to animate a wholesale lazy
    // stack replacement while it is establishing the bottom anchor.
    // Kept small so opening a chat lays out only what fits on screen plus
    // some scroll-back; older rows are revealed a page at a time.
    private static let initialMessageLimit = 60
    /// Rows in the very first frame of a newly opened chat: enough to fill
    /// the pane. The rest of `initialMessageLimit` is added right after,
    /// above the visible area, so the chat appears sooner (every row costs
    /// a few milliseconds to build and lay out).
    private static let firstPaintMessageLimit = 20
    private static let messagePageSize = 100
    private static let topLoadThreshold: CGFloat = 72
    private static let bottomPinThreshold: CGFloat = 24

    /// A compact projection of ScrollGeometry. Unlike row `onAppear`, these
    /// values describe what is actually inside the viewport. An eager VStack
    /// creates both its first and last rows even when they are far offscreen,
    /// so using sentinel lifecycle callbacks as visibility signals caused
    /// downward scrolling to prepend older pages and jump the viewport up.
    private struct ScrollMetrics: Equatable {
        let visibleMinY: CGFloat
        let visibleMaxY: CGFloat
        let contentHeight: CGFloat
        let nearTop: Bool
        let nearBottom: Bool
    }

    let chat: Chat
    @EnvironmentObject private var store: AppStore
    @Environment(\.interfaceZoomScale) private var zoomScale

    /// Tracks whether the user is "at the bottom" — the auto-scroll pin.
    @State private var pinnedToBottom: Bool = true

    /// Counts new messages received while the user was scrolled up.
    @State private var unseenSinceScroll: Int = 0

    /// id of the last message we have rendered. Used to detect arrivals.
    @State private var lastRenderedID: String?

    /// Set when the user is near the top and we should fire backlog.
    @State private var lastBacklogSentAt: Date = .distantPast

    /// Until this moment, ignore the bottom sentinel scrolling out of view.
    /// Right after a chat opens, rows resolve their real heights (thumbnails,
    /// audio players, transcripts) over several layout passes, which briefly
    /// shoves the sentinel off-screen. Treating that as "the user scrolled
    /// up" broke open-at-bottom: the pin was lost before layout settled.
    @State private var settleDeadline: Date = .distantPast

    @State private var hasReachedInitialBottom: Bool = false

    /// Treat backlog as a user gesture, not a layout side effect: an automatic
    /// request blocks the backend's command worker for up to 10 s.
    @State private var userHasScrolled: Bool = false
    @State private var scrollPhase: ScrollPhase = .idle

    /// Remains set across an initially empty render so the bottom-anchor task
    /// runs again when cached/backend messages populate the selected chat.
    @State private var needsInitialBottomAnchor: Bool = true

    /// Feeding SwiftUI a multi-thousand-message history can monopolize the
    /// main actor. Keep a bounded tail in the view hierarchy and reveal older
    /// in-memory pages as the user reaches the top. The bounded page is laid
    /// out eagerly: a lazy stack can resolve a bottom sentinel from estimates
    /// without materializing any real rows, producing an indefinitely blank
    /// conversation until the user scrolls.
    @State private var renderedMessageLimit: Int = Self.firstPaintMessageLimit

    private var allMessages: [Message] {
        let raw = store.messagesByChat[chat.id] ?? []
        let needle = store.inChatSearch.trimmingCharacters(in: .whitespaces).lowercased()
        guard store.inChatSearchVisible, !needle.isEmpty else { return raw }
        return raw.filter { $0.text.lowercased().contains(needle) }
    }

    private var messages: [Message] {
        Self.visibleTail(of: allMessages, limit: renderedMessageLimit)
    }

    var body: some View {
        // Materialize the bounded tail once per body evaluation. Calling the
        // computed `messages` property from every row used to rebuild and
        // retain-copy the whole bounded slice hundreds of times during a
        // single stack layout pass. On multi-thousand-message chats that
        // amplified SwiftUI's measurement work enough to peg the main thread.
        let visibleMessages = messages
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(visibleMessages.enumerated()), id: \.element.id) { idx, msg in
                            if Self.shouldShowSeparator(at: idx, in: visibleMessages) {
                                DaySeparator(date: msg.timestamp)
                            }
                            MessageBubble(
                                message: msg,
                                isGroup: chat.isGroup,
                                palette: store.palette,
                                translation: store.translations[msg.id],
                                transcription: store.transcriptions[msg.id],
                                savedPath: store.savedFiles[msg.id]?.path,
                                onOpenAttachment: {
                                    store.selectedMessageID = msg.id
                                    store.openMedia(msg.id)
                                },
                                isRevoked: store.revokedMessageIDs.contains(msg.id)
                            )
                            .equatable()
                            .id(msg.id)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(store.selectedMessageID == msg.id
                                        ? Color.accentColor.opacity(0.14)
                                        : Color.clear)
                            )
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .move(edge: msg.fromMe ? .trailing : .leading)),
                                removal: .opacity
                            ))
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture(count: 1).onEnded {
                                store.selectedMessageID = msg.id
                            })
                            // Double-click on an attachment opens it in the
                            // host app (PRD §4.5).
                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                if msg.hasAttachment {
                                    store.selectedMessageID = msg.id
                                    store.openMedia(msg.id)
                                }
                            })
                            .contextMenu { messageContextMenu(for: msg) }
                            .popover(
                                isPresented: Binding(
                                    get: { store.infoPopover?.messageID == msg.id },
                                    set: { if !$0, store.infoPopover?.messageID == msg.id { store.infoPopover = nil } }
                                ),
                                arrowEdge: .leading
                            ) {
                                InfoPopoverContent(text: store.infoPopover?.text ?? "")
                            }
                        }
                        bottomAnchor
                    }
                    // No bottom padding: the anchor below supplies that space,
                    // so "scroll to the anchor" and the scroll view's own
                    // bottom anchoring land on exactly the same offset.
                    .padding([.horizontal, .top], 12)
                }
                // Make the latest message the scroll view's own initial
                // anchor. The explicit scrollTo calls below still handle
                // messages/backlog that arrive after the first layout.
                .defaultScrollAnchor(.bottom)
                .onScrollPhaseChange { _, phase, context in
                    scrollPhase = phase
                    guard phase == .interacting || phase == .tracking else { return }
                    userHasScrolled = true

                    // If a new gesture begins while already inside the top
                    // threshold, geometry will not cross the threshold again.
                    // Permit one page for this explicit user interaction.
                    if context.geometry.visibleRect.minY <= Self.topLoadThreshold,
                       !store.loadingChatIDs.contains(chat.id) {
                        revealOlderMessagesOrRequestBacklog()
                    }
                }
                .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                    let visible = geometry.visibleRect
                    return ScrollMetrics(
                        visibleMinY: visible.minY,
                        visibleMaxY: visible.maxY,
                        contentHeight: geometry.contentSize.height,
                        nearTop: visible.minY <= Self.topLoadThreshold,
                        nearBottom: visible.maxY >= geometry.contentSize.height - Self.bottomPinThreshold
                    )
                } action: { oldMetrics, newMetrics in
                    handleScrollGeometryChange(
                        from: oldMetrics,
                        to: newMetrics,
                        proxy: proxy
                    )
                }
                .onChange(of: visibleMessages.last?.id) { _, newID in
                    handleNewMessage(newID: newID, messages: visibleMessages, proxy: proxy)
                }
                // Backlog: when older history is prepended, either stay
                // pinned to the bottom (the common case — the user is just
                // reading the latest messages) or re-anchor on the message
                // they were looking at (PRD §4.3 scrolling & history).
                .onChange(of: visibleMessages.first?.id) { oldFirst, newFirst in
                    guard newFirst != oldFirst else { return }
                    if pinnedToBottom {
                        proxy.scrollTo("__bottom", anchor: .bottom)
                    } else if let oldFirst, visibleMessages.contains(where: { $0.id == oldFirst }) {
                        proxy.scrollTo(oldFirst, anchor: .top)
                    }
                }
                // Transcriptions and translations that pop in under bubbles
                // change the content height; the geometry handler above keeps
                // the view pinned to the bottom when that happens.
                .onChange(of: zoomScale) { _, _ in
                    guard pinnedToBottom else { return }
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo("__bottom", anchor: .bottom)
                    }
                }
                .onChange(of: store.inChatSearch) { _, _ in
                    renderedMessageLimit = Self.initialMessageLimit
                }
                .onChange(of: allMessages.count) { oldCount, newCount in
                    if newCount > Self.initialMessageLimit, oldCount <= Self.initialMessageLimit {
                        Diagnostics.shared.info(
                            "message-render",
                            "large thread windowed chat=\(Diagnostics.shared.token(for: chat.id)) total=\(newCount) visible=\(min(newCount, renderedMessageLimit))"
                        )
                    }
                    // If the user had already exposed the whole local buffer,
                    // include messages returned by a real backlog request too.
                    // Do not do this for the initial cached(120) -> full(3,000+)
                    // replacement: that is precisely the render storm this
                    // window prevents.
                    guard userHasScrolled,
                          newCount > oldCount,
                          renderedMessageLimit >= oldCount else { return }
                    renderedMessageLimit = min(
                        newCount,
                        renderedMessageLimit + (newCount - oldCount)
                    )
                }
                .onAppear {
                    renderedMessageLimit = Self.firstPaintMessageLimit
                    pinnedToBottom = true
                    hasReachedInitialBottom = false
                    userHasScrolled = false
                    scrollPhase = .idle
                    needsInitialBottomAnchor = true
                    settleDeadline = Date().addingTimeInterval(1.0)
                    lastRenderedID = visibleMessages.last?.id
                    Diagnostics.shared.info(
                        "message-render",
                        "window initialized chat=\(Diagnostics.shared.token(for: chat.id)) total=\(allMessages.count) visible=\(visibleMessages.count)"
                    )
                    logDrawTime(visible: visibleMessages.count)
                }
                .task {
                    // Once the first frame is on screen, add the older rows
                    // of the opening window. Cancelled, and never paid for,
                    // if the user has already moved on to another chat.
                    try? await Task.sleep(for: .milliseconds(30))
                    guard !Task.isCancelled,
                          renderedMessageLimit < Self.initialMessageLimit else { return }
                    renderedMessageLimit = Self.initialMessageLimit
                }
                .task(id: visibleMessages.last?.id) {
                    // `defaultScrollAnchor(.bottom)` already opens the thread
                    // at the bottom; this only re-asserts it while row heights
                    // finish resolving. It must always target the same spot:
                    // alternating between the last message and the anchor
                    // (7 pt apart) made every chat switch visibly shake.
                    guard needsInitialBottomAnchor, !visibleMessages.isEmpty else { return }
                    for delayMS in [0, 50, 100, 200, 400] {
                        if delayMS > 0 {
                            try? await Task.sleep(for: .milliseconds(delayMS))
                        } else {
                            await Task.yield()
                        }
                        guard !Task.isCancelled, !userHasScrolled else { return }
                        proxy.scrollTo("__bottom", anchor: .bottom)
                    }
                    needsInitialBottomAnchor = false
                    Diagnostics.shared.debug(
                        "message-render",
                        "initial bottom anchor established chat=\(Diagnostics.shared.token(for: chat.id))"
                    )
                }
            }

            if visibleMessages.isEmpty {
                Group {
                    if store.loadingChatIDs.contains(chat.id) {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("Loading messages…")
                        }
                    } else {
                        Text("No messages in this conversation")
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }

            if !pinnedToBottom && unseenSinceScroll > 0 {
                pillButton(count: unseenSinceScroll) {
                    pinnedToBottom = true
                    unseenSinceScroll = 0
                }
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: unseenSinceScroll)
        .animation(.easeInOut(duration: 0.18), value: pinnedToBottom)
    }

    /// A stable target for programmatic scroll-to-bottom operations, and the
    /// last thing in the content: its bottom edge is the content's bottom
    /// edge. Its height plus the row spacing above it is the gap under the
    /// newest message. Actual viewport position is measured by
    /// `onScrollGeometryChange` above.
    private var bottomAnchor: some View {
        Color.clear.frame(height: 13)
            .id("__bottom")
    }

    private func handleScrollGeometryChange(
        from oldMetrics: ScrollMetrics,
        to newMetrics: ScrollMetrics,
        proxy: ScrollViewProxy
    ) {
        let isUserDriven = scrollPhase == .tracking
            || scrollPhase == .interacting
            || scrollPhase == .decelerating

        if newMetrics.nearBottom {
            hasReachedInitialBottom = true
            pinnedToBottom = true
            unseenSinceScroll = 0
        } else if isUserDriven,
                  hasReachedInitialBottom,
                  Date() >= settleDeadline {
            pinnedToBottom = false
        }

        // Reveal history only while a real user gesture is moving toward the
        // physical top and crosses into the threshold. Content re-layouts and
        // programmatic scrolls cannot satisfy this guard.
        let movingTowardTop = newMetrics.visibleMinY < oldMetrics.visibleMinY - 1
        if isUserDriven,
           userHasScrolled,
           movingTowardTop,
           !oldMetrics.nearTop,
           newMetrics.nearTop,
           !store.loadingChatIDs.contains(chat.id) {
            revealOlderMessagesOrRequestBacklog()
        }

        // Media previews, translations and transcripts may resolve to a new
        // height asynchronously. If the user was pinned and did not initiate
        // the movement, preserve the bottom instead of allowing layout to
        // nudge the conversation upward.
        let contentHeightChanged = abs(newMetrics.contentHeight - oldMetrics.contentHeight) > 0.5
        if contentHeightChanged,
           pinnedToBottom,
           hasReachedInitialBottom,
           !isUserDriven,
           !newMetrics.nearBottom {
            Task { @MainActor in
                await Task.yield()
                guard pinnedToBottom else { return }
                proxy.scrollTo("__bottom", anchor: .bottom)
            }
        }
    }

    /// Logs how long the main thread took from the click to this chat's
    /// first committed frame. The block below runs right after SwiftUI hands
    /// the frame over for drawing.
    private func logDrawTime(visible: Int) {
        guard let click = store.lastChatClick, click.chatID == chat.id else { return }
        let token = Diagnostics.shared.token(for: chat.id)
        DispatchQueue.main.async {
            let parts = click.at.duration(to: .now).components
            let ms = Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
            Diagnostics.shared.info("message-render", "chat drawn chat=\(token) visible=\(visible) since_click_ms=\(ms)")
        }
    }

    private func handleNewMessage(newID: String?, messages: [Message], proxy: ScrollViewProxy) {
        guard let newID, newID != lastRenderedID else { return }

        // Sending a message always follows it to the bottom, no matter how
        // far up the user had scrolled — mirroring WhatsApp. Only messages
        // from OTHERS respect the reading position and feed the pill.
        let isOwn = messages.last?.fromMe == true
        if pinnedToBottom || isOwn {
            pinnedToBottom = true
            unseenSinceScroll = 0
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo("__bottom", anchor: .bottom)
            }
        } else {
            unseenSinceScroll += 1
        }
        lastRenderedID = newID
    }

    private func revealOlderMessagesOrRequestBacklog() {
        let total = allMessages.count
        if renderedMessageLimit < total {
            let previousLimit = renderedMessageLimit
            renderedMessageLimit = min(total, previousLimit + Self.messagePageSize)
            Diagnostics.shared.info(
                "message-render",
                "window expanded chat=\(Diagnostics.shared.token(for: chat.id)) total=\(total) visible=\(renderedMessageLimit)"
            )
            return
        }
        triggerBacklog()
    }

    /// Throttle: don't fire `RequestBacklog` more than once every 750 ms even
    /// if the user keeps scrolling at the top edge.
    private func triggerBacklog() {
        let now = Date()
        guard now.timeIntervalSince(lastBacklogSentAt) > 0.75 else { return }
        lastBacklogSentAt = now
        store.requestBacklog()
    }

    private nonisolated static func shouldShowSeparator(at idx: Int, in messages: [Message]) -> Bool {
        if idx == 0 { return true }
        let prev = messages[idx - 1].timestamp
        let curr = messages[idx].timestamp
        return !Calendar.current.isDate(prev, inSameDayAs: curr)
    }

    nonisolated static func visibleTail<T>(of values: [T], limit: Int) -> [T] {
        guard limit > 0, values.count > limit else {
            return limit > 0 ? values : []
        }
        return Array(values.suffix(limit))
    }

    @ViewBuilder
    private func messageContextMenu(for msg: Message) -> some View {
        if !msg.text.isEmpty || store.transcriptions[msg.id] != nil || store.translations[msg.id] != nil {
            Button("Copy Text") {
                // Same preference order as the TUI's `c`: transcript, then
                // translation, then the raw body.
                let text = store.transcriptions[msg.id]
                    ?? store.translations[msg.id]
                    ?? msg.text
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                store.toasts.append(.init(severity: .success, text: "Copied"))
            }
        }
        if !msg.text.isEmpty {
            Button("Translate") {
                store.selectedMessageID = msg.id
                store.forceTranslate(msg.id)
            }
        }
        if msg.hasAttachment {
            Button("Save to Downloads…") { store.downloadMedia(msg.id) }
            Button("Open") { store.openMedia(msg.id) }
        } else {
            Button("Save (no attachment)") { store.toasts.append(.init(severity: .info, text: "No attachment on this message")) }
                .disabled(true)
        }
        Divider()
        Button("Get Info") {
            store.selectedMessageID = msg.id
            store.requestInfo(for: msg.id)
        }
        if msg.fromMe {
            Divider()
            Button("Delete for Everyone", role: .destructive) {
                store.selectedMessageID = msg.id
                store.requestRevokeConfirmation = true
            }
        }
    }

    private func pillButton(count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                Text("\(count) new message\(count == 1 ? "" : "s")")
            }
            .font(AppTypography.font(size: 12, scale: zoomScale, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
    }
}

private struct ChatHeader: View {
    let chat: Chat
    @EnvironmentObject private var store: AppStore
    @Environment(\.interfaceZoomScale) private var zoomScale

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(chatID: chat.id, name: chat.name, palette: store.palette, connected: store.status.connected, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.name)
                    .font(AppTypography.font(size: 15, scale: zoomScale, weight: .semibold))
                if chat.isGroup {
                    Text("Group")
                        .font(AppTypography.font(size: 12, scale: zoomScale))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Renders the latest `InfoText` payload in a small popover anchored to the
/// message that triggered "Get info". PRD §6.2 Phase 2.
private struct InfoPopoverContent: View {
    let text: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
        }
        .frame(maxWidth: 360, maxHeight: 280)
    }
}
