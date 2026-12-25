import Foundation

/// Mirrors the proto `MessageKind` enum. Always switch on this exhaustively —
/// never use `default:` — so a new variant from the backend forces a compile
/// error here. (PRD §3.3.)
public enum MessageKind: String, Sendable, Hashable, CaseIterable, Codable {
    case text
    case image
    case video
    case audio
    case document
    case sticker
    case poll
    case unknown
}
