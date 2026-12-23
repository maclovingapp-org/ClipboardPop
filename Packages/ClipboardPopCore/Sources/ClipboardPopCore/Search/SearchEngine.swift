import Foundation

/// One record's searchable text, folded and normalised to UTF-8 bytes. Lives only in memory.
public struct SearchEntry: Sendable, Hashable {
    public var id: UUID
    public var kind: ClipKind
    public var isPinned: Bool
    public var folded: [UInt8]

    public init(id: UUID, kind: ClipKind, isPinned: Bool, text: String) {
        self.id = id
        self.kind = kind
        self.isPinned = isPinned
        self.folded = Array(SearchEngine.fold(text).utf8)
    }

    public init(summary: ClipSummary) {
        self.init(id: summary.id, kind: summary.kind, isPinned: summary.isPinned, text: summary.metadata.searchText)
    }
}

/// Case-, width- and diacritic-insensitive multi-term search over the in-memory index.
/// Never persisted, never handed to Spotlight or any other indexer.
///
/// Both the index and the query are folded and NFC-normalised the same way, so a plain byte
/// substring search (memmem) is exact and fast for every script, including Bangla and emoji.
public enum SearchEngine {
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    public static func terms(in query: String) -> [[UInt8]] {
        fold(query).split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
    }

    /// Returns matching ids in the entries' order, or nil if the task was cancelled.
    public static func search(_ entries: [SearchEntry], query: String, filter: HistoryFilter) -> [UUID]? {
        let terms = terms(in: query)
        var result: [UUID] = []
        result.reserveCapacity(min(entries.count, 256))
        for (index, entry) in entries.enumerated() {
            if index & 127 == 0, Task.isCancelled { return nil }
            guard filter.includes(kind: entry.kind, isPinned: entry.isPinned) else { continue }
            if terms.allSatisfy({ contains(entry.folded, $0) }) { result.append(entry.id) }
        }
        return result
    }

    /// Asynchronous variant that runs on the global executor (off the caller's actor) and observes
    /// the calling task's cancellation.
    @concurrent public static func searchInBackground(_ entries: [SearchEntry], query: String, filter: HistoryFilter) async -> [UUID]? {
        search(entries, query: query, filter: filter)
    }

    static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard needle.count <= haystack.count else { return false }
        return haystack.withUnsafeBytes { h in
            needle.withUnsafeBytes { n in
                memmem(h.baseAddress, h.count, n.baseAddress, n.count) != nil
            }
        }
    }
}
