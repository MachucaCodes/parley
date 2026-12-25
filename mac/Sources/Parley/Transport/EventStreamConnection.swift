import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2

/// Owns the long-lived bidirectional `EventStream` to the backend.
///
/// Lifecycle (per [PRD.md](PRD.md) §2.4):
///   1. Open one stream at app start over a Unix domain socket.
///   2. First message is always a `ConnectHandshake`.
///   3. Subsequent `ClientMessage` envelopes are pushed via `send(_:)`.
///   4. Inbound `ServerEvent`s are exposed as an `AsyncStream` for the store.
///
/// Reconnection / backoff lives on top of this in `transport.run(...)`; see
/// the `reconnect` todo for backoff specifics.
@available(macOS 15.0, *)
actor EventStreamConnection {
    /// Default viewport sent in the handshake. Matches the Rust TUI defaults
    /// (`tui/src/client.rs:42-49`). Re-send a fresh handshake when the
    /// visible message area resizes meaningfully.
    static let defaultViewportRows: Int32 = 40
    static let defaultViewportCols: Int32 = 120

    static let clientVersion: String = "swiftui-1.0.0"

    /// Where outgoing `ClientMessage`s are queued. The producer side of the
    /// `eventStream` RPC drains this continuation.
    private var outboundContinuation: AsyncStream<Parley_ClientMessage>.Continuation?

    /// Cancellation handle for the background `Task` that drives the RPC.
    private var runTask: Task<Void, Never>?

    /// Currently-applied viewport. We deduplicate identical handshake re-sends.
    private var lastSentViewport: (rows: Int32, cols: Int32) = (0, 0)

    private let socketPath: String
    private let onEvent: @Sendable (Parley_ServerEvent) async -> Void
    private let onStateChange: @Sendable (RunState) async -> Void

    enum RunState: Sendable, Equatable {
        case connecting
        case connected
        case disconnected(reason: String?)
    }

    init(
        socketPath: String,
        onEvent: @escaping @Sendable (Parley_ServerEvent) async -> Void,
        onStateChange: @escaping @Sendable (RunState) async -> Void
    ) {
        self.socketPath = socketPath
        self.onEvent = onEvent
        self.onStateChange = onStateChange
    }

    /// Open the stream and run it. Returns when the stream ends or throws.
    func run() async throws {
        let (outbound, continuation) = AsyncStream<Parley_ClientMessage>.makeStream(
            bufferingPolicy: .unbounded
        )
        outboundContinuation = continuation

        // Always re-prime the handshake on every (re)connect.
        lastSentViewport = (0, 0)

        await onStateChange(.connecting)

        let transport = try HTTP2ClientTransport.Posix(
            target: .unixDomainSocket(path: socketPath),
            transportSecurity: .plaintext
        )

        try await withGRPCClient(transport: transport) { grpcClient in
            let client = Parley_Parley.Client(wrapping: grpcClient)

            // Send the handshake first thing; the backend rejects the stream
            // otherwise (`backend/server/grpc_server.go:33-40`).
            self.queueHandshake(
                rows: Self.defaultViewportRows,
                cols: Self.defaultViewportCols
            )

            try await client.eventStream(
                requestProducer: { [outbound] writer in
                    for await message in outbound {
                        try await writer.write(message)
                    }
                },
                onResponse: { [onEvent, onStateChange] response in
                    await onStateChange(.connected)
                    for try await event in response.messages {
                        await onEvent(event)
                    }
                }
            )
        }
    }

    /// Send a `ClientMessage` envelope; safe to call before the stream is
    /// fully connected (it'll be buffered).
    func send(_ msg: Parley_ClientMessage) {
        outboundContinuation?.yield(msg)
    }

    /// Re-send a `ConnectHandshake` if the viewport changed.
    func updateViewport(rows: Int32, cols: Int32) {
        guard rows != lastSentViewport.rows || cols != lastSentViewport.cols else {
            return
        }
        queueHandshake(rows: rows, cols: cols)
    }

    /// Cancel the in-flight stream so the runner can reconnect.
    func cancel() {
        outboundContinuation?.finish()
        outboundContinuation = nil
        runTask?.cancel()
        runTask = nil
    }

    // MARK: -

    private func queueHandshake(rows: Int32, cols: Int32) {
        var handshake = Parley_ConnectHandshake()
        handshake.viewportRows = rows
        handshake.viewportCols = cols
        handshake.clientVersion = Self.clientVersion
        var msg = Parley_ClientMessage()
        msg.msg = .handshake(handshake)
        outboundContinuation?.yield(msg)
        lastSentViewport = (rows, cols)
    }
}
