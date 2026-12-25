import SwiftUI

/// Local fallback palette used to color sender names and avatar circles. The
/// backend's `ColorList` event is currently never emitted, so we don't depend
/// on it (see exploration notes for the backend §10).
public enum ColorPalette {
    /// Hex strings (without `#`) — kept as strings so they round-trip through
    /// the `ColorList` proto if the backend ever starts sending one.
    public static let fallback: [String] = [
        "F94144", "F3722C", "F8961E", "F9844A", "F9C74F",
        "90BE6D", "43AA8B", "4D908E", "577590", "277DA1",
        "9B5DE5", "F15BB5", "00BBF9", "00F5D4", "EF476F",
    ]

    public static func color(forID id: String, palette: [String]) -> Color {
        guard !palette.isEmpty else { return .accentColor }
        let bucket = abs(stableHash(id)) % palette.count
        return Color(hex: palette[bucket]) ?? .accentColor
    }

    /// FNV-1a 64-bit. Stable across runs, unlike Swift.Hasher.
    private static func stableHash(_ s: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int(truncatingIfNeeded: hash)
    }
}

extension Color {
    /// Hex (#RRGGBB or RRGGBB) → SwiftUI Color. Returns nil on parse failure.
    init?(hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xff) / 255
        let g = Double((value >> 8) & 0xff) / 255
        let b = Double(value & 0xff) / 255
        self.init(red: r, green: g, blue: b)
    }
}
