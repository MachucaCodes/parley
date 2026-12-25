import Foundation
import OSLog

/// Glue object that owns the backend supervisor and the long-lived
/// `EventStream` connection. Bridges the actor world (`EventStreamConnection`)
/// to the `@MainActor` `AppStore`.
@MainActor
public final class AppConnection: ObservableObject {
    private let log = Logger(subsystem: "io.github.machucacodes.parley", category: "connection")

    /// The active connection actor. Replaced on every reconnect attempt.
    private var connection: EventStreamConnection?

    /// Background task that drives `connection.run()` (and reconnects).
    private var runner: Task<Void, Never>?

    /// Resolved socket path. Cached so reconnects don't re-resolve env vars.
    private var socketPath: String?

    /// Long-lived media fetcher. Lazily created once we know the socket path
    /// so views can call `connection.mediaService.media(for:)` safely.
    public private(set) var mediaService: MediaService?

    /// Profile-picture fetcher, same lifecycle as `mediaService`.
    public private(set) var avatarService: AvatarService?

    /// Stored ref so `reconnect()` can re-enter without a parameter.
    private weak var storeRef: AppStore?

    public init() {}

    /// Start the backend if needed, then open the EventStream and forward
    /// every `ServerEvent` into `store.apply(event:)`.
    public func start(store: AppStore) async {
        let started = ContinuousClock.now
        Diagnostics.shared.info("connection", "start requested")
        storeRef = store
        store.connectionState = .connecting

        // Wire outgoing-envelope dispatcher.
        store.sendEnvelope = { [weak self] envelope in
            Task { await self?.send(envelope) }
        }

        let resolved: String
        do {
            resolved = try await BackendSupervisor.shared.ensureRunning()
        } catch {
            log.error("backend failed to start: \(String(describing: error))")
            store.connectionState = .disconnected
            store.toasts.append(.init(severity: .error, text: "Could not start backend: \(error.localizedDescription)"))
            Diagnostics.shared.error("connection", "backend startup failed duration_ms=\(Self.milliseconds(since: started)) error=\(error.localizedDescription)")
            return
        }
        Diagnostics.shared.info("connection", "backend resolved duration_ms=\(Self.milliseconds(since: started))")
        socketPath = resolved

        if mediaService == nil {
            let resolvedPath = resolved
            mediaService = MediaService(socketPath: { resolvedPath })
        }
        ThumbnailStore.shared.mediaService = mediaService
        if avatarService == nil {
            let resolvedPath = resolved
            avatarService = AvatarService(socketPath: { resolvedPath })
        }

        runner?.cancel()
        runner = Task { [weak self] in
            await self?.runLoop(store: store, socketPath: resolved)
        }
    }

    public func stop() async {
        runner?.cancel()
        runner = nil
        if let connection {
            await connection.cancel()
        }
        connection = nil
    }

    public func reconnect() {
        guard let socketPath, let store = storeRef else { return }
        runner?.cancel()
        runner = Task { [weak self] in
            await self?.runLoop(store: store, socketPath: socketPath)
        }
    }

    /// Send an envelope through the active actor connection. Dropped if the
    /// stream isn't up — the next reconnect re-PROBEs the selected chat, and
    /// idle UI state is harmless.
    private func send(_ envelope: Parley_ClientMessage) async {
        Diagnostics.shared.debug("transport", "sending \(Self.describe(envelope))")
        guard let connection else {
            log.debug("dropping envelope (no active connection): \(String(describing: envelope.msg))")
            Diagnostics.shared.warning("transport", "dropped \(Self.describe(envelope)); no active connection")
            return
        }
        await connection.send(envelope)
    }

    // MARK: -

    /// Backoff schedule (PRD §2.4 / §4.6): start at 500 ms, double up to a 5 s
    /// cap, retry forever. Reset to 500 ms on every successful connect.
    private static let initialBackoff: TimeInterval = 0.5
    private static let maxBackoff:     TimeInterval = 5.0

    /// Mutable on the main actor so the per-connect callback can reset it.
    private var currentBackoff: TimeInterval = AppConnection.initialBackoff

    private func runLoop(store: AppStore, socketPath: String) async {
        currentBackoff = Self.initialBackoff

        while !Task.isCancelled {
            let attemptStarted = ContinuousClock.now
            Diagnostics.shared.info("transport", "opening event stream")
            let conn = EventStreamConnection(
                socketPath: socketPath,
                onEvent: { [weak self] event in
                    await self?.handle(event: event, store: store)
                },
                onStateChange: { [weak self] state in
                    await self?.handle(state: state, store: store)
                    if state == .connected {
                        await self?.onConnected()
                    }
                }
            )
            connection = conn

            do {
                try await conn.run()
                log.info("event stream ended cleanly; will reconnect")
                Diagnostics.shared.warning("transport", "event stream ended duration_ms=\(Self.milliseconds(since: attemptStarted)); reconnecting")
            } catch is CancellationError {
                log.info("stream cancelled")
                Diagnostics.shared.info("transport", "event stream cancelled")
                return
            } catch {
                log.error("stream error: \(String(describing: error))")
                Diagnostics.shared.error("transport", "event stream error duration_ms=\(Self.milliseconds(since: attemptStarted)) error=\(error.localizedDescription)")
            }

            let delay = currentBackoff
            store.connectionState = .reconnecting(nextAttemptIn: delay)

            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            currentBackoff = min(currentBackoff * 2, Self.maxBackoff)
        }
    }

    /// Per-connect hook. Re-PROBEs the selected chat and resets backoff so
    /// the next failure starts at the bottom of the schedule again.
    private func onConnected() async {
        currentBackoff = Self.initialBackoff
        Diagnostics.shared.info("transport", "event stream connected")
        guard let store = storeRef else { return }
        if let id = store.selectedChatID, let connection {
            await connection.send(.selectChat(id, intent: .probe))
        }
    }

    private func handle(state: EventStreamConnection.RunState, store: AppStore) async {
        await MainActor.run {
            switch state {
            case .connecting:    store.connectionState = .connecting
            case .connected:     store.connectionState = .connected
            case .disconnected:  store.connectionState = .disconnected
            }
        }
    }

    private func handle(event: Parley_ServerEvent, store: AppStore) async {
        Diagnostics.shared.debug("transport", "received \(Self.describe(event))")
        await MainActor.run {
            store.apply(event: event)
        }
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }

    private static func describe(_ envelope: Parley_ClientMessage) -> String {
        switch envelope.msg {
        case .none: return "empty-envelope"
        case .handshake: return "handshake"
        case .selectChat(let value): return "select-chat chat=\(Diagnostics.shared.token(for: value.chatID)) intent=\(value.intent)"
        case .requestBacklog: return "request-backlog"
        case .sendText: return "send-text"
        case .sendMedia: return "send-media"
        case .markRead: return "mark-read"
        case .markUnread: return "mark-unread"
        case .login: return "login"
        case .disconnect: return "disconnect"
        case .logout: return "logout"
        case .downloadMedia: return "download-media"
        case .openMedia: return "open-media"
        case .revoke: return "revoke"
        case .sendReaction: return "send-reaction"
        case .prefetchChats: return "prefetch-chats"
        case .leaveGroup: return "leave-group"
        case .createGroup: return "create-group"
        case .groupMember: return "group-member"
        case .setSubject: return "set-subject"
        case .getInfo: return "get-info"
        case .getURL: return "get-url"
        case .showMedia: return "show-media"
        case .sendImage: return "send-image"
        case .sendVideo: return "send-video"
        case .sendAudio: return "send-audio"
        case .forceTranslate: return "force-translate"
        case .chatAction(let value): return "chat-action action=\(value.action) chat=\(Diagnostics.shared.token(for: value.chatID))"
        }
    }

    private static func describe(_ event: Parley_ServerEvent) -> String {
        switch event.event {
        case .none: return "empty-event"
        case .chatList(let value): return "chat-list count=\(value.chats.count)"
        case .chatMessages(let value): return "chat-messages chat=\(Diagnostics.shared.token(for: value.chatID)) count=\(value.messages.count)"
        case .newMessage: return "new-message"
        case .newTranslation: return "new-translation"
        case .newTranscription: return "new-transcription"
        case .statusUpdate: return "status-update"
        case .errorEvent: return "error-event"
        case .infoText: return "info-text"
        case .fileReady: return "file-ready"
        case .openFile: return "open-file"
        case .modelProgress(let value): return "model-progress name=\(value.modelName) bytes=\(value.downloadedBytes)/\(value.totalBytes)"
        case .colorList: return "color-list"
        case .messageStatus(let value): return "message-status count=\(value.messageIds.count)"
        }
    }
}
