import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2
import UniformTypeIdentifiers

/// Fetches message media bytes via the dedicated `GetMedia` RPC. Concatenates
/// every chunk into a single in-memory blob and caches by `messageID`.
///
/// Lifecycle: each call opens its own short-lived gRPC client over the same
/// Unix domain socket the event stream uses. That is a deliberate choice —
/// `GetMedia` was split out of the event stream specifically so large payloads
/// would not block the main control channel (`parley.proto:13-14`).
@available(macOS 15.0, *)
public actor MediaService {
    /// Resolved media for a single message id.
    public struct Blob: Sendable, Equatable {
        public let data: Data
        public let mimeType: String
        public let totalSize: Int64

        public init(data: Data, mimeType: String, totalSize: Int64) {
            self.data = data
            self.mimeType = mimeType
            self.totalSize = totalSize
        }
    }

    /// Bridge to the backend supervisor's resolved socket path.
    private let socketPath: @Sendable () async -> String?

    /// Hard cap on the in-memory cache. ~64 entries × tens of MB each is the
    /// rough budget; eviction is strict LRU.
    private let cacheLimit: Int

    /// `messageID -> Blob`. We track LRU order via `cacheOrder`.
    private var cache: [String: Blob] = [:]
    private var cacheOrder: [String] = []

    /// In-flight fetches deduped by message id, so two views asking for the
    /// same image only trigger one RPC.
    private var inflight: [String: Task<Blob, Error>] = [:]

    /// AVFoundation needs a file URL for reliable seeking and playback. Keep
    /// one bounded, process-local copy so generating the poster and pressing
    /// play never download or rewrite the same video twice.
    private let playbackDirectory: URL
    private var localFiles: [String: URL] = [:]
    private var localFileOrder: [String] = []
    private var localFileInflight: [String: Task<URL, Error>] = [:]

    public init(socketPath: @escaping @Sendable () async -> String?, cacheLimit: Int = 64) {
        self.socketPath = socketPath
        self.cacheLimit = cacheLimit
        self.playbackDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Parley", isDirectory: true)
            .appendingPathComponent("Media-\(UUID().uuidString)", isDirectory: true)
    }

    /// Returns cached bytes if present, otherwise fetches via `GetMedia`.
    public func media(for messageID: String) async throws -> Blob {
        if let blob = cache[messageID] {
            touch(messageID)
            Diagnostics.shared.debug("media", "cache hit message=\(Diagnostics.shared.token(for: messageID)) bytes=\(blob.data.count)")
            return blob
        }
        if let task = inflight[messageID] {
            Diagnostics.shared.debug("media", "joined in-flight fetch message=\(Diagnostics.shared.token(for: messageID))")
            return try await task.value
        }
        let started = ContinuousClock.now
        Diagnostics.shared.info("media", "fetch started message=\(Diagnostics.shared.token(for: messageID))")
        let task = Task<Blob, Error> { try await self.performFetch(messageID: messageID) }
        inflight[messageID] = task
        defer { inflight[messageID] = nil }

        do {
            let blob = try await task.value
            store(blob, for: messageID)
            Diagnostics.shared.info("media", "fetch completed message=\(Diagnostics.shared.token(for: messageID)) bytes=\(blob.data.count) duration_ms=\(Self.milliseconds(since: started))")
            return blob
        } catch {
            Diagnostics.shared.error("media", "fetch failed message=\(Diagnostics.shared.token(for: messageID)) duration_ms=\(Self.milliseconds(since: started)) error=\(Self.describe(error))")
            throw error
        }
    }

    /// Returns a local file suitable for AVFoundation playback. The fetched
    /// blob remains covered by the regular memory cache while this file has a
    /// separate LRU lifecycle on disk.
    public func localFile(for messageID: String, preferredMimeType: String = "") async throws -> URL {
        if let url = localFiles[messageID], FileManager.default.fileExists(atPath: url.path) {
            touchLocalFile(messageID)
            Diagnostics.shared.debug("media", "playback file cache hit message=\(Diagnostics.shared.token(for: messageID))")
            return url
        }
        if let task = localFileInflight[messageID] {
            Diagnostics.shared.debug("media", "joined playback file preparation message=\(Diagnostics.shared.token(for: messageID))")
            return try await task.value
        }

        let started = ContinuousClock.now
        let token = Diagnostics.shared.token(for: messageID)
        Diagnostics.shared.info("media", "playback file preparation started message=\(token)")
        let task = Task<URL, Error> {
            let blob = try await self.media(for: messageID)
            return try self.writeLocalFile(
                blob,
                messageID: messageID,
                preferredMimeType: preferredMimeType
            )
        }
        localFileInflight[messageID] = task
        defer { localFileInflight[messageID] = nil }

        do {
            let url = try await task.value
            storeLocalFile(url, for: messageID)
            Diagnostics.shared.info("media", "playback file preparation completed message=\(token) duration_ms=\(Self.milliseconds(since: started))")
            return url
        } catch {
            Diagnostics.shared.error("media", "playback file preparation failed message=\(token) duration_ms=\(Self.milliseconds(since: started)) error=\(error.localizedDescription)")
            throw error
        }
    }

    /// Drop everything. Used on logout / chat reset.
    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
        localFiles.removeAll()
        localFileOrder.removeAll()
        try? FileManager.default.removeItem(at: playbackDirectory)
    }

    // MARK: -

    private func performFetch(messageID: String) async throws -> Blob {
        guard let path = await socketPath() else {
            throw MediaError.noSocket
        }
        let transport = try HTTP2ClientTransport.Posix(
            target: .unixDomainSocket(path: path),
            transportSecurity: .plaintext
        )

        var req = Parley_MediaRequest()
        req.messageID = messageID

        return try await withGRPCClient(transport: transport) { grpcClient in
            let client = Parley_Parley.Client(wrapping: grpcClient)
            return try await client.getMedia(req) { response in
                var bytes = Data()
                var mime = ""
                var total: Int64 = 0
                for try await chunk in response.messages {
                    if mime.isEmpty { mime = chunk.mimeType }
                    if total == 0 { total = chunk.totalSize }
                    bytes.append(chunk.data)
                }
                return Blob(data: bytes, mimeType: mime, totalSize: total)
            }
        }
    }

    private func touch(_ id: String) {
        if let idx = cacheOrder.firstIndex(of: id) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(id)
    }

    private func store(_ blob: Blob, for id: String) {
        cache[id] = blob
        touch(id)
        while cacheOrder.count > cacheLimit, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func writeLocalFile(
        _ blob: Blob,
        messageID: String,
        preferredMimeType: String
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: playbackDirectory,
            withIntermediateDirectories: true
        )
        let mimeType = blob.mimeType.isEmpty ? preferredMimeType : blob.mimeType
        let fileExtension = UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "mp4"
        let url = playbackDirectory
            .appendingPathComponent(Diagnostics.shared.token(for: messageID))
            .appendingPathExtension(fileExtension)
        try blob.data.write(to: url, options: .atomic)
        return url
    }

    private func touchLocalFile(_ id: String) {
        if let idx = localFileOrder.firstIndex(of: id) {
            localFileOrder.remove(at: idx)
        }
        localFileOrder.append(id)
    }

    private func storeLocalFile(_ url: URL, for id: String) {
        localFiles[id] = url
        touchLocalFile(id)
        while localFileOrder.count > cacheLimit, let oldest = localFileOrder.first {
            localFileOrder.removeFirst()
            if let evictedURL = localFiles.removeValue(forKey: oldest) {
                try? FileManager.default.removeItem(at: evictedURL)
            }
        }
    }

    public enum MediaError: Error, LocalizedError {
        case noSocket
        public var errorDescription: String? {
            switch self {
            case .noSocket: return "Backend socket is not yet available."
            }
        }
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }

    private static func describe(_ error: Error) -> String {
        if let rpc = error as? RPCError {
            return "gRPC \(rpc.code): \(rpc.message)"
        }
        return String(describing: error)
    }
}
