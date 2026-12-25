import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Ready-to-draw previews for image, sticker, document and video messages.
///
/// Opening a chat used to fetch every preview's full-size bytes through the
/// backend and decode them on the main thread, so each switch showed grey
/// placeholders that then popped into differently sized pictures. Previews
/// are now shrunk once, off the main thread, and kept both in memory (so a
/// bubble can draw its picture in its very first frame) and on disk (so they
/// survive relaunches without asking the backend again).
final class ThumbnailStore: @unchecked Sendable {
    static let shared = ThumbnailStore()

    /// Previews are drawn at most 340×420 points; 1,024 pixels covers that
    /// on a Retina screen with room to spare.
    static let maxPixelSize = 1_024

    /// Set by `AppConnection` once the backend is reachable. Used for
    /// background prefetching only; views pass their own service.
    @MainActor var mediaService: MediaService?

    private let memory: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 300 * 1_024 * 1_024
        return cache
    }()
    private let directory: URL
    private let io = DispatchQueue(label: "Parley.ThumbnailStore", qos: .utility)
    private let maxDiskFiles = 4_000

    init(baseDirectory: URL? = nil) {
        let caches = baseDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = caches.appendingPathComponent("Parley/Thumbnails", isDirectory: true)
        io.async { [directory, maxDiskFiles] in
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.trim(directory: directory, keeping: maxDiskFiles)
        }
    }

    // MARK: - Lookup

    /// The preview if it is already decoded in memory. Cheap enough to call
    /// while a view is being created.
    func memoryImage(for messageID: String) -> NSImage? {
        memory.object(forKey: messageID as NSString)
    }

    /// The preview from memory or, failing that, from disk. Decoding happens
    /// off the main thread.
    func cachedImage(for messageID: String) async -> NSImage? {
        if let image = memoryImage(for: messageID) { return image }
        let url = fileURL(for: messageID)
        let decoded: CGImage? = await withCheckedContinuation { continuation in
            io.async {
                guard let data = try? Data(contentsOf: url) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: Self.downsample(data, maxPixelSize: Self.maxPixelSize))
            }
        }
        guard let decoded else { return nil }
        return remember(decoded, for: messageID)
    }

    func hasCachedImage(for messageID: String) -> Bool {
        memoryImage(for: messageID) != nil
            || FileManager.default.fileExists(atPath: fileURL(for: messageID).path)
    }

    // MARK: - Producing previews

    /// Fetches the message's bytes and turns them into a preview, for images,
    /// stickers and documents. Returns `nil` when nothing drawable came back.
    func makeImage(
        for messageID: String,
        kind: MessageKind,
        service: MediaService
    ) async throws -> NSImage? {
        let blob = try await service.media(for: messageID)
        return await makeImage(from: blob, messageID: messageID, kind: kind)
    }

    /// Turns already-fetched bytes into a preview and caches it.
    func makeImage(from blob: MediaService.Blob, messageID: String, kind: MessageKind) async -> NSImage? {
        let data = blob.data
        let isImage = blob.mimeType.hasPrefix("image/")
        let decoded: CGImage? = await Task.detached(priority: .userInitiated) {
            switch kind {
            case .image, .sticker:
                return Self.downsample(data, maxPixelSize: Self.maxPixelSize)
            case .video:
                // A video's bytes are only an image when the backend fell
                // back to the JPEG poster stored with the message.
                return isImage ? Self.downsample(data, maxPixelSize: Self.maxPixelSize) : nil
            case .document:
                return isImage
                    ? Self.downsample(data, maxPixelSize: Self.maxPixelSize)
                    : Self.renderFirstPDFPage(data, maxPixelSize: Self.maxPixelSize)
            case .audio, .text, .poll, .unknown:
                return nil
            }
        }.value
        guard let decoded else { return nil }
        return store(decoded, for: messageID, keepTransparency: kind == .sticker)
    }

    /// Caches a picture made elsewhere, such as a video's poster frame.
    @discardableResult
    func store(_ image: CGImage, for messageID: String, keepTransparency: Bool = false) -> NSImage {
        let result = remember(image, for: messageID)
        let url = fileURL(for: messageID)
        io.async {
            Self.write(image, to: url, asPNG: keepTransparency)
        }
        return result
    }

    // MARK: - Prefetch

    private let prefetchQueue = ThumbnailPrefetchQueue()

    /// Warms previews for the newest media of chats the user is likely to
    /// open next. Videos are skipped: their preview needs the whole file.
    @MainActor
    func prefetch(_ messages: [Message]) {
        guard let service = mediaService else { return }
        let candidates = messages.filter {
            ($0.kind == .image || $0.kind == .sticker || $0.kind == .document) && !$0.isOptimistic
        }
        guard !candidates.isEmpty else { return }
        Task { await prefetchQueue.enqueue(candidates.map { ($0.id, $0.kind) }, store: self, service: service) }
    }

    // MARK: - Internals

    private func remember(_ image: CGImage, for messageID: String) -> NSImage {
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        memory.setObject(nsImage, forKey: messageID as NSString, cost: image.width * image.height * 4)
        return nsImage
    }

    private func fileURL(for messageID: String) -> URL {
        directory.appendingPathComponent(Diagnostics.shared.token(for: messageID)).appendingPathExtension("img")
    }

    /// Decodes and shrinks in one step, so a 4,000-pixel photo is never held
    /// in memory at full size.
    static func downsample(_ data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              image.width > 0, image.height > 0 else { return nil }
        return image
    }

    static func renderFirstPDFPage(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(maxPixelSize) / max(box.width, box.height)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private static func write(_ image: CGImage, to url: URL, asPNG: Bool) {
        let type = (asPNG ? UTType.png : UTType.jpeg).identifier as CFString
        let temporary = url.appendingPathExtension("tmp")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else { return }
        let properties = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, asPNG ? nil : properties)
        guard CGImageDestinationFinalize(destination) else { return }
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: temporary)
        if FileManager.default.fileExists(atPath: temporary.path) {
            try? FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    /// Keeps the folder bounded by dropping the least recently written files.
    private static func trim(directory: URL, keeping limit: Int) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys
        ), files.count > limit else { return }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Runs background preview fetches two at a time, in the order requested, so
/// prefetching never competes with the chat the user is looking at.
private actor ThumbnailPrefetchQueue {
    private var pending: [(id: String, kind: MessageKind)] = []
    private var queued: Set<String> = []
    private var running = 0
    private let maxConcurrent = 2

    func enqueue(_ items: [(String, MessageKind)], store: ThumbnailStore, service: MediaService) {
        for (id, kind) in items where !queued.contains(id) && !store.hasCachedImage(for: id) {
            queued.insert(id)
            pending.append((id, kind))
        }
        drain(store: store, service: service)
    }

    private func drain(store: ThumbnailStore, service: MediaService) {
        while running < maxConcurrent, !pending.isEmpty {
            let item = pending.removeFirst()
            running += 1
            Task.detached(priority: .utility) { [weak self] in
                let started = ContinuousClock.now
                do {
                    let image = try await store.makeImage(for: item.id, kind: item.kind, service: service)
                    let parts = started.duration(to: .now).components
                    let ms = Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
                    Diagnostics.shared.debug(
                        "thumbnail-prefetch",
                        "done message=\(Diagnostics.shared.token(for: item.id)) ok=\(image != nil) duration_ms=\(ms)"
                    )
                } catch {
                    Diagnostics.shared.debug(
                        "thumbnail-prefetch",
                        "failed message=\(Diagnostics.shared.token(for: item.id)) error=\(error.localizedDescription)"
                    )
                }
                await self?.finished(store: store, service: service)
            }
        }
    }

    private func finished(store: ThumbnailStore, service: MediaService) {
        running -= 1
        drain(store: store, service: service)
    }
}
