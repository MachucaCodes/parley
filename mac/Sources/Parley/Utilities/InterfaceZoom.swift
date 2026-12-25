import Foundation
import SwiftUI

/// Persistent, application-wide text zoom. Level zero is the carefully
/// chosen default typography; each step mirrors a browser-style 10% zoom.
enum InterfaceZoom {
    static let minimumLevel = -3
    static let maximumLevel = 6
    static let defaultLevel = 0

    static func clamped(_ level: Int) -> Int {
        min(max(level, minimumLevel), maximumLevel)
    }

    static func scale(for level: Int) -> CGFloat {
        CGFloat(pow(1.10, Double(clamped(level))))
    }

    static func percentage(for level: Int) -> Int {
        Int((scale(for: level) * 100).rounded())
    }
}

@MainActor
final class InterfaceZoomController: ObservableObject {
    @Published private(set) var level: Int

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        level = InterfaceZoom.clamped(defaults.integer(forKey: SettingsKeys.interfaceZoomLevel))
    }

    var scale: CGFloat { InterfaceZoom.scale(for: level) }
    var percentage: Int { InterfaceZoom.percentage(for: level) }
    var canZoomIn: Bool { level < InterfaceZoom.maximumLevel }
    var canZoomOut: Bool { level > InterfaceZoom.minimumLevel }
    var canReset: Bool { level != InterfaceZoom.defaultLevel }

    func zoomIn() { setLevel(level + 1) }
    func zoomOut() { setLevel(level - 1) }
    func reset() { setLevel(InterfaceZoom.defaultLevel) }

    private func setLevel(_ requestedLevel: Int) {
        let next = InterfaceZoom.clamped(requestedLevel)
        guard next != level else { return }
        level = next
        defaults.set(next, forKey: SettingsKeys.interfaceZoomLevel)
        Diagnostics.shared.info("interface-zoom", "changed level=\(next) percent=\(percentage)")
    }
}

private struct InterfaceZoomScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var interfaceZoomScale: CGFloat {
        get { self[InterfaceZoomScaleKey.self] }
        set { self[InterfaceZoomScaleKey.self] = newValue }
    }
}

enum AppTypography {
    static func font(
        size: CGFloat,
        scale: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        .system(size: size * scale, weight: weight, design: design)
    }
}
