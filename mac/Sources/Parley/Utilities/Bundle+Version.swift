import Foundation

extension Bundle {
    /// `CFBundleShortVersionString`, falling back to "dev" when running from a
    /// SwiftPM build (which has no Info.plist).
    var shortVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }
}
