import Foundation

/// A UI hint containing the tail of threads the user has already opened.
/// Live `ChatMessages` events always replace it, so the backend remains the
/// authority. Keeping one small file per chat makes a cold-launch selection
/// feel immediate without decoding every conversation at startup.
actor RecentMessageCache {
    static let shared = RecentMessageCache()

    private struct Payload: Codable {
        let chatID: String
        let messages: [Message]
    }

    private let directory: URL
    private let limit = 120

    init(baseDirectory: URL? = nil) {
        let support = baseDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = support.appendingPathComponent("Parley/RecentMessages", isDirectory: true)
    }

    func load(chatID: String) -> [Message]? {
        let started = ContinuousClock.now
        defer {
            let ms = Int(started.duration(to: .now).cacheSeconds * 1_000)
            Diagnostics.shared.debug("message-cache", "read chat=\(Diagnostics.shared.token(for: chatID)) duration_ms=\(ms)")
        }
        do {
            let data = try Data(contentsOf: fileURL(for: chatID))
            let payload = try Self.decoder.decode(Payload.self, from: data)
            guard payload.chatID == chatID else { return nil }
            return payload.messages
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            Diagnostics.shared.warning("message-cache", "read failed chat=\(Diagnostics.shared.token(for: chatID)) error=\(error.localizedDescription)")
            return nil
        }
    }

    func save(chatID: String, messages: [Message]) {
        let started = ContinuousClock.now
        let tail = Array(messages.suffix(limit)).filter { !$0.isOptimistic }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(Payload(chatID: chatID, messages: tail))
            try data.write(to: fileURL(for: chatID), options: .atomic)
            let ms = Int(started.duration(to: .now).cacheSeconds * 1_000)
            Diagnostics.shared.debug("message-cache", "wrote chat=\(Diagnostics.shared.token(for: chatID)) messages=\(tail.count) bytes=\(data.count) duration_ms=\(ms)")
        } catch {
            Diagnostics.shared.warning("message-cache", "write failed chat=\(Diagnostics.shared.token(for: chatID)) error=\(error.localizedDescription)")
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileURL(for chatID: String) -> URL {
        directory.appendingPathComponent(Diagnostics.shared.token(for: chatID)).appendingPathExtension("json")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

private extension Duration {
    var cacheSeconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
