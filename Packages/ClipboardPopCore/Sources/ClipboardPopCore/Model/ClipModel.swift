import Foundation

/// The broad category of a history record. Persisted inside the encrypted metadata blob.
public enum ClipKind: Int, Sendable, Codable, CaseIterable, Hashable {
    case text = 0
    case link = 1
    case richText = 2
    case image = 3
    case files = 4

    /// Text, links and formatted text all appear under the "Text" filter.
    public var isTextual: Bool { self == .text || self == .link || self == .richText }
}

/// The panel's filter chips.
public enum HistoryFilter: String, Sendable, CaseIterable, Hashable, Codable {
    case all, text, images, files, pinned

    public func includes(kind: ClipKind, isPinned: Bool) -> Bool {
        switch self {
        case .all: true
        case .text: kind.isTextual
        case .images: kind == .image
        case .files: kind == .files
        case .pinned: isPinned
        }
    }
}

/// One pasteboard representation (a UTI plus its bytes), stored exactly as copied.
public struct ClipRepresentation: Sendable, Codable, Hashable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

/// One `NSPasteboardItem`'s worth of representations. Multi-item copies (several files,
/// several selections) keep one entry per pasteboard item so restoring does not flatten them.
public struct ClipPasteboardItem: Sendable, Codable, Hashable {
    public var representations: [ClipRepresentation]

    public init(representations: [ClipRepresentation]) {
        self.representations = representations
    }

    public func data(for type: String) -> Data? {
        representations.first { $0.type == type }?.data
    }

    public var types: [String] { representations.map(\.type) }
}

/// The full stored payload of a history record. Encrypted at rest.
public struct ClipPayload: Sendable, Codable, Hashable {
    public var items: [ClipPasteboardItem]

    public init(items: [ClipPasteboardItem]) {
        self.items = items
    }

    public var byteCount: Int {
        items.reduce(0) { $0 + $1.representations.reduce(0) { $0 + $1.data.count } }
    }

    /// The first plain-text representation, if any.
    public var plainText: String? {
        for item in items {
            if let data = item.data(for: PasteboardTypes.plainText), let text = String(data: data, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    /// Plain text for every item joined by newlines (used for the plain-text copy variant of multi-item clips).
    public var joinedPlainText: String? {
        let parts = items.compactMap { item -> String? in
            item.data(for: PasteboardTypes.plainText).flatMap { String(data: $0, encoding: .utf8) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

/// How sure we are about where a copy came from.
public enum SourceConfidence: Int, Sendable, Codable, Hashable {
    /// The copying app declared itself with the `org.nspasteboard.source` marker.
    case explicit = 0
    /// The same app was frontmost for the whole interval in which the change happened.
    case frontmostStable = 1
    /// Unknown: we will not guess.
    case unknown = 2
}

public struct SourceAttribution: Sendable, Codable, Hashable {
    public var bundleID: String?
    public var name: String?
    public var confidence: SourceConfidence

    public init(bundleID: String?, name: String?, confidence: SourceConfidence) {
        self.bundleID = bundleID
        self.name = name
        self.confidence = confidence
    }

    public static let unknown = SourceAttribution(bundleID: nil, name: nil, confidence: .unknown)

    /// A label is only shown when attribution is reliable.
    public var displayName: String? {
        confidence == .unknown ? nil : name
    }
}

/// Decrypted descriptive data for a record. Persisted encrypted; held in memory to drive the list and search.
public struct ClipMetadata: Sendable, Codable, Hashable {
    public var kind: ClipKind
    /// Up to a few hundred characters for the row preview, original line breaks kept.
    public var previewText: String
    /// Capped text used for in-memory search (content, URL, file names, source label).
    public var searchText: String
    /// Link host, first file name, etc.
    public var title: String?
    public var linkURL: String?
    public var fileNames: [String]
    public var filePaths: [String]
    public var fileCount: Int
    public var imagePixelWidth: Int?
    public var imagePixelHeight: Int?
    public var imageTypeLabel: String?
    public var source: SourceAttribution
    public var hasRichText: Bool
    public var isCodeLike: Bool
    public var characterCount: Int
    public var lineCount: Int
    public var itemCount: Int

    public init(
        kind: ClipKind,
        previewText: String,
        searchText: String,
        title: String? = nil,
        linkURL: String? = nil,
        fileNames: [String] = [],
        filePaths: [String] = [],
        fileCount: Int = 0,
        imagePixelWidth: Int? = nil,
        imagePixelHeight: Int? = nil,
        imageTypeLabel: String? = nil,
        source: SourceAttribution = .unknown,
        hasRichText: Bool = false,
        isCodeLike: Bool = false,
        characterCount: Int = 0,
        lineCount: Int = 0,
        itemCount: Int = 1
    ) {
        self.kind = kind
        self.previewText = previewText
        self.searchText = searchText
        self.title = title
        self.linkURL = linkURL
        self.fileNames = fileNames
        self.filePaths = filePaths
        self.fileCount = fileCount
        self.imagePixelWidth = imagePixelWidth
        self.imagePixelHeight = imagePixelHeight
        self.imageTypeLabel = imageTypeLabel
        self.source = source
        self.hasRichText = hasRichText
        self.isCodeLike = isCodeLike
        self.characterCount = characterCount
        self.lineCount = lineCount
        self.itemCount = itemCount
    }
}

/// The in-memory description of a stored record (no payload bytes).
public struct ClipSummary: Sendable, Identifiable, Hashable {
    public let id: UUID
    public var createdAt: Date
    public var lastUsedAt: Date
    public var isPinned: Bool
    public var pinnedAt: Date?
    public var payloadByteCount: Int
    public var storedByteCount: Int
    public var hasThumbnail: Bool
    public var metadata: ClipMetadata

    public init(
        id: UUID,
        createdAt: Date,
        lastUsedAt: Date,
        isPinned: Bool,
        pinnedAt: Date?,
        payloadByteCount: Int,
        storedByteCount: Int,
        hasThumbnail: Bool,
        metadata: ClipMetadata
    ) {
        self.id = id
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.isPinned = isPinned
        self.pinnedAt = pinnedAt
        self.payloadByteCount = payloadByteCount
        self.storedByteCount = storedByteCount
        self.hasThumbnail = hasThumbnail
        self.metadata = metadata
    }

    public var kind: ClipKind { metadata.kind }
}
