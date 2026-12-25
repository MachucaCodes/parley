import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2

/// Fetches chat profile pictures via the unary `GetAvatar` RPC and caches
/// them for the session. A `nil` cache entry means "this chat has no picture"
/// — negative results are worth remembering because WhatsApp rate-limits
/// profile-picture lookups and most chats simply have no photo visible to us.
@available(macOS 15.0, *)
public actor AvatarService {
    private let socketPath: @Sendable () async -> String?

    /// `chatID -> image bytes`, `nil` = known to have no avatar.
    private var cache: [String: Data?] = [:]

    /// In-flight fetches deduped by chat id.
    private var inflight: [String: Task<Data?, Never>] = [:]

    public init(socketPath: @escaping @Sendable () async -> String?) {
        self.socketPath = socketPath
    }

    /// Returns the avatar bytes for a chat, or `nil` when it has none.
    /// Failures (offline, transient errors) also return `nil` but are NOT
    /// negatively cached, so a later scroll retries them.
    public func avatar(for chatID: String) async -> Data? {
        if let cached = cache[chatID] {
            return cached
        }
        if let task = inflight[chatID] {
            return await task.value
        }
        let task = Task<Data?, Never> { await self.performFetch(chatID: chatID) }
        inflight[chatID] = task
        defer { inflight[chatID] = nil }
        return await task.value
    }

    /// Drop everything. Used on logout.
    public func clearCache() {
        cache.removeAll()
    }

    // MARK: -

    private func performFetch(chatID: String) async -> Data? {
        let started = ContinuousClock.now
        let token = Diagnostics.shared.token(for: chatID)
        // A couple of retries with a pause: launch-time bursts can race the
        // backend's WhatsApp connection or trip its rate limiter.
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return nil }
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(1.5 * Double(attempt)))
            }
            guard let path = await socketPath() else { continue }

            do {
                let transport = try HTTP2ClientTransport.Posix(
                    target: .unixDomainSocket(path: path),
                    transportSecurity: .plaintext
                )

                var req = Parley_AvatarRequest()
                req.chatID = chatID
                req.preview = true  // ~96px is plenty for rows and headers

                let data: Data? = try await withGRPCClient(transport: transport) { grpcClient in
                    let client = Parley_Parley.Client(wrapping: grpcClient)
                    let response = try await client.getAvatar(req)
                    return response.data.isEmpty ? nil : response.data
                }
                cache[chatID] = data
                Diagnostics.shared.debug("avatar", "fetch completed chat=\(token) bytes=\(data?.count ?? 0) attempts=\(attempt + 1) duration_ms=\(Self.milliseconds(since: started))")
                return data
            } catch let error as RPCError where error.code == .notFound {
                // Authoritative "no picture" — cache the miss.
                cache[chatID] = Data?.none
                Diagnostics.shared.debug("avatar", "not found chat=\(token) attempts=\(attempt + 1) duration_ms=\(Self.milliseconds(since: started))")
                return nil
            } catch {
                // Transient (backend restarting, offline) — loop and retry.
                Diagnostics.shared.warning("avatar", "fetch attempt failed chat=\(token) attempt=\(attempt + 1) error=\(error.localizedDescription)")
                continue
            }
        }
        Diagnostics.shared.error("avatar", "fetch exhausted retries chat=\(token) duration_ms=\(Self.milliseconds(since: started))")
        return nil
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}
