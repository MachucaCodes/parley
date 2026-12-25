import Foundation
import OSLog

/// Persists the most-recent `ChatList` to disk so the next launch can render
/// something meaningful before the live stream catches up. PRD §7 acceptance:
/// "cold launch shows chat list within ~1 s".
///
/// We write at most once per coalesced batch and always overwrite, so disk
/// churn is bounded by chat-list churn, not by message frequency.
enum LaunchHintCache {
    private static let log = Logger(subsystem: "io.github.machucacodes.parley", category: "launchhint")

    /// `~/Library/Application Support/Parley/launch-hint.json`.
    private static var fileURL: URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let dir = support.appendingPathComponent("Parley", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("launch-hint.json")
    }

    static func load() -> [Chat]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder.iso8601.decode([Chat].self, from: data)
        } catch {
            log.error("failed to load launch hint: \(String(describing: error))")
            return nil
        }
    }

    static func save(_ chats: [Chat]) {
        do {
            let data = try JSONEncoder.iso8601.encode(chats)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            log.error("failed to write launch hint: \(String(describing: error))")
        }
    }
}

private extension JSONEncoder {
    static let iso8601: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}

private extension JSONDecoder {
    static let iso8601: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
