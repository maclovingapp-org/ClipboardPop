import AppKit
import ClipboardPopCore
import UniformTypeIdentifiers

/// Bounded caches for decrypted thumbnails, file icons and file availability.
/// Everything is dropped when the panel closes.
final class ThumbnailCache {
    private let images = NSCache<NSUUID, NSImage>()
    private let icons = NSCache<NSString, NSImage>()
    private var availability: [String: Bool] = [:]
    private unowned let history: HistoryStore

    init(history: HistoryStore) {
        self.history = history
        images.countLimit = 160
        images.totalCostLimit = 24_000_000
        icons.countLimit = 200
    }

    func cachedImage(for id: UUID) -> NSImage? {
        images.object(forKey: id as NSUUID)
    }

    /// Row thumbnails: the stored thumbnail is decrypted on demand and decoded off the main thread
    /// directly at row size (3× the 40 pt tile), so a row holds ~60 KB, not a 360 px bitmap.
    func thumbnail(for id: UUID) async -> NSImage? {
        if let cached = cachedImage(for: id) { return cached }
        guard let data = await history.thumbnail(for: id),
              let cgImage = await Self.decode(data, maxPixelSize: Int(DS.Size.imageThumb * 3)) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        images.setObject(image, forKey: id as NSUUID, cost: cgImage.width * cgImage.height * 4)
        return image
    }

    @concurrent nonisolated private static func decode(_ data: Data, maxPixelSize: Int) async -> CGImage? {
        ImageProcessing.downsample(data, maxPixelSize: maxPixelSize)
    }

    /// The Finder icon for an existing file, or a generic icon for its type when it is missing.
    func icon(forPath path: String) -> NSImage {
        if let cached = icons.object(forKey: path as NSString) { return cached }
        let image: NSImage
        if availability[path] == true {
            image = NSWorkspace.shared.icon(forFile: path)
        } else {
            let ext = (path as NSString).pathExtension
            image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
        icons.setObject(image, forKey: path as NSString)
        return image
    }

    /// Checks only the referenced paths themselves (a single stat each); never crawls directories.
    func fileExists(_ path: String) async -> Bool {
        if let known = availability[path] { return known }
        let exists = await Task.detached(priority: .utility) { FileManager.default.fileExists(atPath: path) }.value
        availability[path] = exists
        icons.removeObject(forKey: path as NSString)
        return exists
    }

    func releaseAll() {
        images.removeAllObjects()
        icons.removeAllObjects()
        availability.removeAll()
    }
}
