import AppKit
import Foundation

/// A snapshot that passed every policy check and is ready to persist.
public struct ProcessedClip: Sendable {
    public var payload: ClipPayload
    public var metadata: ClipMetadata
    public var thumbnail: Data?
    /// Deterministic bytes identifying equivalent content. Only a keyed HMAC of this is persisted.
    public var canonicalKey: Data
    public var capturedAt: Date

    public init(payload: ClipPayload, metadata: ClipMetadata, thumbnail: Data?, canonicalKey: Data, capturedAt: Date) {
        self.payload = payload
        self.metadata = metadata
        self.thumbnail = thumbnail
        self.canonicalKey = canonicalKey
        self.capturedAt = capturedAt
    }
}

public enum ProcessingOutcome: Sendable {
    case accepted(ProcessedClip)
    case rejected(CaptureSkipReason)
}

/// Turns a raw snapshot into a storable record. Pure and nonisolated: runs off the main actor.
public enum ClipProcessor {
    public static func process(_ snapshot: RawSnapshot, policy: CapturePolicy) -> ProcessingOutcome {
        let items = snapshot.items
        guard !items.isEmpty else { return .rejected(.empty) }

        if items.contains(where: { $0.data(for: PasteboardTypes.fileURL) != nil }) {
            return processFiles(snapshot, policy: policy)
        }

        let plain = items.compactMap { $0.data(for: PasteboardTypes.plainText).flatMap { String(data: $0, encoding: .utf8) } }
        var text = plain.joined(separator: "\n")
        let hasRich = items.contains { item in
            item.data(for: PasteboardTypes.rtf) != nil || item.data(for: PasteboardTypes.rtfd) != nil || item.data(for: PasteboardTypes.html) != nil
        }
        // An image with only a URL/name attached (e.g. "Copy Image" in a browser) is an image item.
        if text.isEmpty, !hasRich, items.contains(where: { item in item.types.contains(where: PasteboardTypes.isImageType) }) {
            return processImage(snapshot, policy: policy)
        }
        if text.isEmpty, let urlData = items.first?.data(for: PasteboardTypes.url), let urlString = String(data: urlData, encoding: .utf8) {
            text = urlString
        }
        if text.isEmpty, hasRich {
            text = derivedPlainText(items) ?? ""
        }

        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return processText(text, hasRich: hasRich, snapshot: snapshot, policy: policy)
        }
        if items.contains(where: { item in item.types.contains(where: PasteboardTypes.isImageType) }) {
            return processImage(snapshot, policy: policy)
        }
        return .rejected(text.isEmpty ? .unsupported : .empty)
    }

    // MARK: Text

    private static func processText(_ text: String, hasRich: Bool, snapshot: RawSnapshot, policy: CapturePolicy) -> ProcessingOutcome {
        if policy.skipLikelySecrets, SecretDetector.detect(text) != nil {
            return .rejected(.likelySecret)
        }
        let payload = ClipPayload(items: snapshot.items)
        guard payload.byteCount <= policy.payloadCapBytes else { return .rejected(.tooLarge(bytes: payload.byteCount)) }

        let link = TextAnalysis.singleLink(in: text)
        let kind: ClipKind = link != nil ? .link : (hasRich ? .richText : .text)
        let title = link.flatMap(TextAnalysis.displayHost(of:))
        let sourceName = snapshot.source.displayName ?? ""
        let search = [TextAnalysis.bounded(text, characters: TextAnalysis.searchCharacterLimit), title ?? "", sourceName]
            .filter { !$0.isEmpty }.joined(separator: "\n")

        let metadata = ClipMetadata(
            kind: kind,
            previewText: TextAnalysis.preview(of: text),
            searchText: search,
            title: title,
            linkURL: link?.absoluteString,
            source: snapshot.source,
            hasRichText: hasRich,
            isCodeLike: link == nil && TextAnalysis.looksLikeCode(text),
            characterCount: text.count,
            lineCount: TextAnalysis.lineCount(of: text),
            itemCount: snapshot.items.count
        )
        var key = Data("T\u{0}".utf8)
        key.append(Data(text.utf8))
        return .accepted(ProcessedClip(payload: payload, metadata: metadata, thumbnail: nil, canonicalKey: key, capturedAt: snapshot.capturedAt))
    }

    private static func derivedPlainText(_ items: [ClipPasteboardItem]) -> String? {
        for item in items {
            if let rtf = item.data(for: PasteboardTypes.rtf),
               let attributed = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
                return attributed.string
            }
            if let html = item.data(for: PasteboardTypes.html), let text = TextAnalysis.plainText(fromHTML: html) {
                return text
            }
        }
        return nil
    }

    // MARK: Files

    private static func processFiles(_ snapshot: RawSnapshot, policy: CapturePolicy) -> ProcessingOutcome {
        var items: [ClipPasteboardItem] = []
        var paths: [String] = []
        for item in snapshot.items {
            guard let data = item.data(for: PasteboardTypes.fileURL),
                  let string = String(data: data, encoding: .utf8),
                  let url = URL(string: string), url.isFileURL else { continue }
            paths.append(url.path(percentEncoded: false))
            items.append(ClipPasteboardItem(representations: item.representations.filter { $0.type == PasteboardTypes.fileURL || $0.type == PasteboardTypes.plainText }))
        }
        guard !paths.isEmpty else { return .rejected(.unsupported) }
        let names = paths.map { path -> String in
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? path : name
        }
        let shownNames = Array(names.prefix(50))
        let preview = shownNames.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
        let search = (shownNames + [snapshot.source.displayName ?? ""]).joined(separator: "\n")
        let metadata = ClipMetadata(
            kind: .files,
            previewText: preview,
            searchText: String(search.prefix(TextAnalysis.searchCharacterLimit)),
            title: names.first,
            fileNames: shownNames,
            filePaths: Array(paths.prefix(50)),
            fileCount: paths.count,
            source: snapshot.source,
            itemCount: items.count
        )
        var key = Data("F\u{0}".utf8)
        key.append(Data(paths.joined(separator: "\n").utf8))
        return .accepted(ProcessedClip(payload: ClipPayload(items: items), metadata: metadata, thumbnail: nil, canonicalKey: key, capturedAt: snapshot.capturedAt))
    }

    // MARK: Images

    private static func processImage(_ snapshot: RawSnapshot, policy: CapturePolicy) -> ProcessingOutcome {
        // Single image clips: use the first item that carries one.
        guard let item = snapshot.items.first(where: { $0.types.contains(where: PasteboardTypes.isImageType) }),
              let rep = item.representations.first(where: { PasteboardTypes.isImageType($0.type) }) else {
            return .rejected(.unsupported)
        }
        let inspection: ImageProcessing.Inspection
        do {
            inspection = try ImageProcessing.inspect(rep.data, maxPixels: policy.maxImagePixels, maxDimension: policy.maxImageDimension)
        } catch .tooLarge {
            return .rejected(.imageTooLarge)
        } catch {
            return .rejected(.processingFailed)
        }

        var stored = rep
        var thumbnail: Data?
        if rep.type == PasteboardTypes.tiff {
            // Uncompressed TIFF is stored as lossless PNG; restoring offers both types again.
            // One decode feeds both the PNG and the thumbnail.
            guard let converted = ImageProcessing.pngAndThumbnail(fromTIFF: rep.data, hasAlpha: inspection.hasAlpha) else {
                return .rejected(.processingFailed)
            }
            stored = ClipRepresentation(type: PasteboardTypes.png, data: converted.png)
            thumbnail = converted.thumbnail
        }
        guard stored.data.count <= policy.payloadCapBytes else { return .rejected(.tooLarge(bytes: stored.data.count)) }

        var reps = [stored]
        // Keep a small textual companion (e.g. a URL or name) if the source offered one.
        for type in [PasteboardTypes.url, PasteboardTypes.urlName] {
            if let data = item.data(for: type), data.count < 8192 { reps.append(ClipRepresentation(type: type, data: data)) }
        }
        let payload = ClipPayload(items: [ClipPasteboardItem(representations: reps)])
        if thumbnail == nil { thumbnail = ImageProcessing.thumbnail(from: stored.data, hasAlpha: inspection.hasAlpha) }
        let label = PasteboardTypes.imageLabel(for: rep.type)
        let metadata = ClipMetadata(
            kind: .image,
            previewText: "Image \(inspection.pixelWidth) × \(inspection.pixelHeight)",
            searchText: ["image", label, snapshot.source.displayName ?? ""].joined(separator: "\n"),
            imagePixelWidth: inspection.pixelWidth,
            imagePixelHeight: inspection.pixelHeight,
            imageTypeLabel: label,
            source: snapshot.source,
            itemCount: 1
        )
        var key = Data("I\u{0}".utf8)
        key.append(stored.data)
        return .accepted(ProcessedClip(payload: payload, metadata: metadata, thumbnail: thumbnail, canonicalKey: key, capturedAt: snapshot.capturedAt))
    }
}
