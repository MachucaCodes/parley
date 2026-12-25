import Foundation

#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

public enum MediaSendKind: String, Sendable {
    case image, video, audio, document

    /// Infer a send-kind from a file URL, mirroring PRD §4.4:
    /// image/* → IMAGE, video/* → VIDEO, audio/* → AUDIO, else DOCUMENT.
    public static func infer(from url: URL) -> MediaSendKind {
        guard let type = UTType(filenameExtension: url.pathExtension) else {
            return .document
        }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return .document
    }

    public var asMessageKind: MessageKind {
        switch self {
        case .image:    return .image
        case .video:    return .video
        case .audio:    return .audio
        case .document: return .document
        }
    }
}
