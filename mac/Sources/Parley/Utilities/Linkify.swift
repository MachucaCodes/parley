import Foundation

/// Turns plain message text into an `AttributedString` whose URLs are tappable
/// links. SwiftUI's `Text` opens `.link` runs with the default browser, which
/// matches the PRD §4.3 guidance that client-side opening is acceptable (the
/// backend `GetUrl` path exists for parity but needs no round-trip here).
enum Linkify {
    private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    /// Every bubble asks for this on every redraw; link detection over long
    /// messages is too slow to repeat that often. NSCache is thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 4_000
        return cache
    }()

    static func attributed(_ text: String) -> AttributedString {
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let result = detectLinks(text)
        cache.setObject(Box(result), forKey: key)
        return result
    }

    private static func detectLinks(_ text: String) -> AttributedString {
        guard let detector else { return AttributedString(text) }

        let ns = text as NSString
        let matches = detector.matches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return AttributedString(text) }

        // Rebuild segment by segment so repeated URLs each get their own run.
        var result = AttributedString()
        var cursor = 0
        for match in matches {
            guard let url = match.url else { continue }
            if match.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                result += AttributedString(plain)
            }
            var link = AttributedString(ns.substring(with: match.range))
            link.link = url
            link.underlineStyle = .single
            result += link
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += AttributedString(ns.substring(from: cursor))
        }
        return result
    }
}
