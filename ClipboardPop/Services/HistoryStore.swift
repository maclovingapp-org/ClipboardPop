import AppKit
import ClipboardPopCore
import Observation

/// Observable, in-memory view of the encrypted history, plus the operations the UI performs.
/// The decrypted metadata held here (previews and capped search text) is the only in-memory index.
@Observable
final class HistoryStore {
    enum State: Equatable {
        case loading
        case ready
        /// Keychain refused, locked, or still waiting on its prompt. Capture is paused; nothing is written.
        case keychainUnavailable(KeyStoreError)
        case keyMissing
        case keyMismatch
        case newerVersion
        case damaged
        case failed(String)

        var isReady: Bool { self == .ready }
    }

    private(set) var state: State = .loading
    private(set) var items: [ClipSummary] = []
    private(set) var damagedRecordCount = 0
    private(set) var usage: HistoryRepository.Usage?
    /// True when the last capture could not fit even after evicting every unpinned record.
    private(set) var storageFull = false
    /// Bumped whenever `items` changes, so views can cheaply re-run searches.
    private(set) var revision = 0

    private(set) var searchEntries: [SearchEntry] = []
    /// Folded search text per record, so a change only folds new or refreshed records.
    @ObservationIgnored private var entryCache: [UUID: SearchEntry] = [:]
    private let repository: HistoryRepository
    private let settings: SettingsStore

    init(repository: HistoryRepository, settings: SettingsStore) {
        self.repository = repository
        self.settings = settings
    }

    // MARK: Loading

    func load() async {
        state = .loading
        do {
            let result = try await repository.open()
            // Fold the search index off the main actor; launch shouldn't wait on 1,000+ folds.
            entryCache = await Self.buildEntries(result.summaries)
            setItems(result.summaries)
            damagedRecordCount = result.damagedRecordCount
            storageFull = false
            state = .ready
            Log.storage.info("History opened: \(result.summaries.count, privacy: .public) records, \(result.damagedRecordCount, privacy: .public) damaged")
            await prune()
            await refreshUsage()
        } catch {
            state = Self.state(for: error)
            Log.storage.error("History unavailable: \(String(describing: self.state), privacy: .public)")
        }
    }

    private static func state(for error: RepositoryError) -> State {
        switch error {
        case .keychain(let keyError): .keychainUnavailable(keyError)
        case .keyMissing: .keyMissing
        case .keyMismatch: .keyMismatch
        case .newerSchema: .newerVersion
        case .corruptDatabase: .damaged
        case .database(let message): .failed(message)
        case .notOpen, .recordNotFound, .damagedRecord: .failed("History could not be opened.")
        }
    }

    @concurrent nonisolated private static func buildEntries(_ summaries: [ClipSummary]) async -> [UUID: SearchEntry] {
        var entries: [UUID: SearchEntry] = [:]
        entries.reserveCapacity(summaries.count)
        for summary in summaries { entries[summary.id] = SearchEntry(summary: summary) }
        return entries
    }

    /// `new` must already be newest-first (the repository returns it that way and every update
    /// below preserves the order), so no re-sort happens per change.
    private func setItems(_ new: [ClipSummary]) {
        var next: [UUID: SearchEntry] = [:]
        next.reserveCapacity(new.count)
        var entries: [SearchEntry] = []
        entries.reserveCapacity(new.count)
        var slim: [ClipSummary] = []
        slim.reserveCapacity(new.count)
        var pinned = 0
        for var summary in new {
            var entry = entryCache[summary.id] ?? SearchEntry(summary: summary)
            entry.isPinned = summary.isPinned
            next[summary.id] = entry
            entries.append(entry)
            // The folded search entry is all search needs; don't keep the text twice in memory.
            if !summary.metadata.searchText.isEmpty { summary.metadata.searchText = "" }
            if summary.isPinned { pinned += 1 }
            slim.append(summary)
        }
        items = slim
        searchEntries = entries
        entryCache = next
        pinnedCount = pinned
        unpinnedCount = slim.count - pinned
        revision &+= 1
    }

    /// Applies an insert/move and removals in a single update.
    private func update(upserting summary: ClipSummary?, removing ids: some Collection<UUID> = [UUID]()) {
        let drop = Set(ids).union(summary.map { [$0.id] } ?? [])
        var copy = drop.isEmpty ? items : items.filter { !drop.contains($0.id) }
        if let summary {
            let index = copy.firstIndex { $0.lastUsedAt <= summary.lastUsedAt } ?? copy.endIndex
            copy.insert(summary, at: index)
        }
        setItems(copy)
    }

    private func upsert(_ summary: ClipSummary) { update(upserting: summary) }

    private func remove(_ ids: some Collection<UUID>) {
        guard !ids.isEmpty else { return }
        update(upserting: nil, removing: ids)
    }

    // MARK: Capture

    enum InsertResult {
        case saved
        case refreshed
        case storageFull
        case failed
    }

    func insert(_ clip: ProcessedClip) async -> InsertResult {
        guard state.isReady else { return .failed }
        do {
            switch try await repository.insert(clip, limits: settings.storageLimits) {
            case .inserted(let summary, let evicted):
                update(upserting: summary, removing: evicted)
                storageFull = false
                if hasExpiredItems() { await prune() } // age limit, only when something expired
                return .saved
            case .refreshed(let summary):
                upsert(summary)
                storageFull = false
                return .refreshed
            case .storageFull:
                storageFull = true
                return .storageFull
            }
        } catch {
            Log.storage.error("Insert failed: \(String(describing: error), privacy: .public)")
            if case .keychain(let e) = error { state = .keychainUnavailable(e) }
            return .failed
        }
    }

    // MARK: User actions

    func payload(for id: UUID) async -> ClipPayload? {
        try? await repository.payload(for: id)
    }

    func thumbnail(for id: UUID) async -> Data? {
        try? await repository.thumbnail(for: id)
    }

    /// Reusing an item moves it to the top once.
    func markUsed(_ id: UUID) async {
        let now = Date()
        guard (try? await repository.markUsed(id, at: now)) == true, var summary = items.first(where: { $0.id == id }) else { return }
        summary.lastUsedAt = now
        upsert(summary)
    }

    /// Toggles from the current state (not a possibly stale snapshot), so a quick double ⌘P undoes itself.
    func togglePinned(_ id: UUID) async {
        guard let current = items.first(where: { $0.id == id }) else { return }
        await setPinned(id, !current.isPinned)
    }

    func setPinned(_ id: UUID, _ pinned: Bool) async {
        do {
            if var summary = items.first(where: { $0.id == id }) {
                // Reflect the change immediately; the write below confirms it.
                summary.isPinned = pinned
                summary.pinnedAt = pinned ? Date() : nil
                upsert(summary)
            }
            try await repository.setPinned(id, pinned: pinned)
            if !pinned { storageFull = false }
            await refreshUsage()
        } catch {
            Log.storage.error("Pin failed: \(String(describing: error), privacy: .public)")
            await load() // resync with disk
        }
    }

    func delete(_ id: UUID) async {
        do {
            try await repository.delete([id])
            remove([id])
            storageFull = false
            await refreshUsage()
        } catch {
            Log.storage.error("Delete failed: \(String(describing: error), privacy: .public)")
        }
    }

    @discardableResult
    func clearUnpinned() async -> Int {
        guard state.isReady else { return 0 }
        do {
            let removed = try await repository.clearUnpinned()
            Log.storage.notice("Cleared \(removed.count, privacy: .public) unpinned items")
            remove(removed)
            storageFull = false
            damagedRecordCount = await repository.damagedRecordCount
            await refreshUsage()
            return removed.count
        } catch {
            Log.storage.error("Clear failed: \(String(describing: error), privacy: .public)")
            return 0
        }
    }

    func deleteAll() async {
        guard state.isReady else { return }
        do {
            try await repository.deleteAll()
            Log.storage.notice("Deleted all \(self.items.count, privacy: .public) items")
            setItems([])
            storageFull = false
            damagedRecordCount = 0
            await refreshUsage()
        } catch {
            Log.storage.error("Delete all failed: \(String(describing: error), privacy: .public)")
        }
    }

    func prune() async {
        guard state.isReady else { return }
        if let removed = try? await repository.prune(limits: settings.storageLimits), !removed.isEmpty {
            Log.storage.notice("Pruned \(removed.count, privacy: .public) items by limits")
            remove(removed)
            storageFull = false
            damagedRecordCount = await repository.damagedRecordCount
            await refreshUsage()
        }
    }

    /// After a limit change: apply it, and re-allow capture that a full store had blocked.
    func limitsChanged() async {
        storageFull = false
        await prune()
        await refreshUsage()
    }

    /// Cheap check (in-memory) before touching the database.
    func pruneIfExpired() async {
        if hasExpiredItems() { await prune() }
    }

    private func hasExpiredItems(now: Date = Date()) -> Bool {
        guard let retention = settings.retention.interval,
              let oldestUnpinned = items.last(where: { !$0.isPinned }) else { return false }
        return oldestUnpinned.lastUsedAt < now.addingTimeInterval(-retention)
    }

    /// Hides records past the age limit immediately (the on-disk prune runs asynchronously).
    func dropExpiredLocally(now: Date = Date()) {
        guard let retention = settings.retention.interval else { return }
        let cutoff = now.addingTimeInterval(-retention)
        let expired = items.filter { !$0.isPinned && $0.lastUsedAt < cutoff }.map(\.id)
        remove(expired)
    }

    /// Whether a Keychain problem might clear up by itself (locked keychain at login, prompt dismissed).
    var isWaitingForKeychain: Bool {
        if case .keychainUnavailable(let error) = state { return error != .accessDenied }
        return false
    }

    func refreshUsage() async {
        guard state.isReady else { return }
        usage = try? await repository.usage()
    }

    func removeDamagedRecords() async {
        _ = try? await repository.removeDamagedRecords()
        await load() // reload so the visible list and counts match disk exactly
    }

    /// Explicit, confirmed reset: deletes history and its key, then starts a fresh encrypted store.
    func resetEverything() async {
        do {
            try await repository.resetEverything()
        } catch {
            Log.storage.error("Reset failed: \(String(describing: error), privacy: .public)")
        }
        setItems([])
        storageFull = false
        await load()
    }

    var repositoryForShutdown: HistoryRepository { repository }

    /// Maintained in `setItems` so views don't scan the whole history per render.
    private(set) var unpinnedCount = 0
    private(set) var pinnedCount = 0
}
