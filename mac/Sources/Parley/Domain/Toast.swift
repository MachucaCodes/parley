import Foundation

public struct Toast: Identifiable, Sendable, Equatable {
    public enum Severity: Sendable, Equatable { case info, success, error }

    public let id: UUID
    public var severity: Severity
    public var text: String
    public var createdAt: Date

    public init(severity: Severity, text: String) {
        self.id = UUID()
        self.severity = severity
        self.text = text
        self.createdAt = Date()
    }
}
