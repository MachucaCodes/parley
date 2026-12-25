import Foundation

/// Mirrors `SelectChat.Intent`. PRD §5.1: PROBE while skimming, COMMIT once the
/// user has settled on a chat.
public enum SelectIntent: Sendable, Equatable {
    case probe
    case commit
}
