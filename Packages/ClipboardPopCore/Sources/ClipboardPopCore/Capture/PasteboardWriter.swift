import AppKit

/// Restores stored representations to a pasteboard.
@MainActor
public enum PasteboardWriter {
    public enum Variant: Sendable {
        /// Every stored representation, one pasteboard item per original item.
        case original
        /// Plain text only (for text and formatted text).
        case plainText
        /// POSIX paths of file references, one per line.
        case filePaths
    }

    public struct WriteResult: Sendable, Equatable {
        /// The pasteboard's change count after the write (record it as a self-write either way:
        /// clearing alone already changed the pasteboard).
        public var changeCount: Int
        public var succeeded: Bool
    }

    /// Writes `payload`. Everything is prepared first, so the pasteboard is only cleared when there
    /// is something to write. Returns `nil` (pasteboard untouched) when the variant has no content.
    @discardableResult
    public static func write(_ payload: ClipPayload, variant: Variant = .original, to pasteboard: NSPasteboard) -> WriteResult? {
        switch variant {
        case .original:
            let items = payload.items.map(makeItem)
            guard !items.isEmpty else { return nil }
            pasteboard.clearContents()
            let ok = pasteboard.writeObjects(items)
            return WriteResult(changeCount: pasteboard.changeCount, succeeded: ok)
        case .plainText:
            guard let text = payload.joinedPlainText ?? derivedText(payload) else { return nil }
            pasteboard.clearContents()
            let ok = pasteboard.setString(text, forType: .string)
            return WriteResult(changeCount: pasteboard.changeCount, succeeded: ok)
        case .filePaths:
            let paths = payload.items.compactMap { item -> String? in
                guard let data = item.data(for: PasteboardTypes.fileURL), let string = String(data: data, encoding: .utf8),
                      let url = URL(string: string) else { return nil }
                return url.path(percentEncoded: false)
            }
            guard !paths.isEmpty else { return nil }
            pasteboard.clearContents()
            let ok = pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
            return WriteResult(changeCount: pasteboard.changeCount, succeeded: ok)
        }
    }

    private static func makeItem(_ stored: ClipPasteboardItem) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        for rep in stored.representations {
            item.setData(rep.data, forType: NSPasteboard.PasteboardType(rep.type))
        }
        // Images are stored as PNG; offer TIFF lazily for apps that only read TIFF.
        let types = Set(stored.types)
        if let png = stored.data(for: PasteboardTypes.png), !types.contains(PasteboardTypes.tiff) {
            let provider = TIFFProvider(png: png)
            item.setDataProvider(provider, forTypes: [.tiff])
            TIFFProvider.retain(provider)
        }
        return item
    }

    private static func derivedText(_ payload: ClipPayload) -> String? {
        for item in payload.items {
            if let rtf = item.data(for: PasteboardTypes.rtf),
               let attributed = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
                return attributed.string
            }
            if let html = item.data(for: PasteboardTypes.html), let text = TextAnalysis.plainText(fromHTML: html) {
                return text
            }
            if let url = item.data(for: PasteboardTypes.url).flatMap({ String(data: $0, encoding: .utf8) }) {
                return url
            }
        }
        return nil
    }
}

/// Converts PNG to TIFF only if another app actually asks for TIFF.
private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private let png: Data
    @MainActor private static var live: [ObjectIdentifier: TIFFProvider] = [:]

    init(png: Data) {
        self.png = png
    }

    @MainActor static func retain(_ provider: TIFFProvider) {
        // Only the most recent clipboard write can still request data.
        live = [ObjectIdentifier(provider): provider]
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = ImageProcessing.tiffData(fromPNG: png) else { return }
        item.setData(tiff, forType: .tiff)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        let id = ObjectIdentifier(self)
        Task { @MainActor in TIFFProvider.live[id] = nil }
    }
}
