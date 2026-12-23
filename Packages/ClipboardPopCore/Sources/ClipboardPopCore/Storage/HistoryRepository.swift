import CryptoKit
import Foundation

public enum RepositoryError: Error, Equatable, Sendable {
    case notOpen
    /// The Keychain refused or could not provide the key. Persistence pauses; nothing is written in plaintext.
    case keychain(KeyStoreError)
    /// History exists on disk but its key is gone from the Keychain.
    case keyMissing
    /// A key exists but does not decrypt this history (e.g. restored from another Mac).
    case keyMismatch
    /// The database was created by a newer ClipboardPop.
    case newerSchema(Int)
    case corruptDatabase
    case database(String)
    case recordNotFound
    case damagedRecord
}

/// The encrypted, transactional history store. All mutations are serialised by the actor.
///
/// Stored unencrypted (needed to operate): record id, created/last-used timestamps, pin flag and
/// time, byte counts, thumbnail presence, and an HMAC fingerprint for de-duplication.
/// Everything else — text, previews, URLs, file names and paths, source app, image data and
/// thumbnails, search text — is AES-GCM encrypted.
public actor HistoryRepository {
    public struct OpenResult: Sendable {
        public var summaries: [ClipSummary]
        public var damagedRecordCount: Int
    }

    public enum InsertOutcome: Sendable {
        case inserted(ClipSummary, evicted: [UUID])
        /// Equivalent content already existed: it moved to the top, keeping its id and pin.
        case refreshed(ClipSummary)
        /// Not enough room even after evicting every unpinned record.
        case storageFull
    }

    public struct Usage: Sendable, Equatable {
        public var storedBytes: Int
        public var fileBytes: Int
        public var unpinnedCount: Int
        public var pinnedCount: Int
        public var pinnedBytes: Int
    }

    /// Fixed allowance per row for SQLite page and index overhead, so the budget covers real disk use.
    public static let rowOverheadBytes = 768

    public nonisolated let directory: URL
    public nonisolated var databaseURL: URL { directory.appending(path: "History.sqlite") }

    private let keyStore: any MasterKeyStore
    private let migrations: [Migration]
    private var db: SQLiteDatabase?
    private var cipher: PayloadCipher?
    private var damagedIDs: Set<UUID> = []

    private let encoder: PropertyListEncoder = {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }()
    private let decoder = PropertyListDecoder()

    public init(directory: URL, keyStore: any MasterKeyStore, migrations: [Migration] = Schema.migrations) {
        self.directory = directory
        self.keyStore = keyStore
        self.migrations = migrations
    }

    // MARK: Opening

    public func open() throws(RepositoryError) -> OpenResult {
        if db == nil {
            try openDatabase()
        }
        guard let db else { throw .notOpen }
        if cipher == nil {
            cipher = try resolveCipher(db)
        }
        return try loadSummaries()
    }

    private func openDatabase() throws(RepositoryError) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let noIndex = directory.appending(path: ".metadata_never_index")
            if !fm.fileExists(atPath: noIndex.path) {
                fm.createFile(atPath: noIndex.path, contents: Data(), attributes: [.posixPermissions: 0o600])
            }
            if !fm.fileExists(atPath: databaseURL.path) {
                // Pre-create with 0600; SQLite gives its WAL/SHM files the same mode.
                fm.createFile(atPath: databaseURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
        } catch {
            throw .database("Could not prepare the history folder.")
        }
        do {
            let connection = try SQLiteDatabase(path: databaseURL.path)
            try connection.execute("PRAGMA auto_vacuum = INCREMENTAL")
            try connection.execute("PRAGMA journal_mode = WAL")
            try connection.execute("PRAGMA synchronous = NORMAL")
            try connection.execute("PRAGMA foreign_keys = ON")
            try connection.execute("PRAGMA secure_delete = FAST")
            try connection.execute("PRAGMA journal_size_limit = 4194304")
            // No full-file integrity scan at launch: it reads every page (the whole history) on each
            // login. Damage is still detected — SQLite reports SQLITE_CORRUPT/NOTADB on access, and
            // undecryptable rows are counted and removable.
            _ = try Schema.migrate(connection, migrations: migrations)
            db = connection
        } catch let error as RepositoryError {
            throw error
        } catch let error as SQLiteError {
            throw error.isCorruption ? .corruptDatabase : .database(error.description)
        } catch {
            throw .database(String(describing: error))
        }
    }

    private static let keyCheckPlaintext = Data("ClipboardPop key check v1".utf8)
    private static let keyCheckContext = "meta:keycheck:v1"

    private func resolveCipher(_ db: SQLiteDatabase) throws(RepositoryError) -> PayloadCipher {
        let keyCheck: Data?
        let rowCount: Int
        do {
            let stmt = try db.prepare("SELECT value FROM meta WHERE key = 'key_check'")
            keyCheck = try stmt.step() ? stmt.data(0) : nil
            rowCount = try db.scalarInt("SELECT COUNT(*) FROM items")
        } catch {
            throw .database(error.description)
        }

        let existingKey: SymmetricKey?
        do {
            existingKey = try keyStore.loadKey()
        } catch {
            throw .keychain(error)
        }

        if let keyCheck {
            guard let key = existingKey else { throw .keyMissing }
            let candidate = PayloadCipher(masterKey: key)
            guard (try? candidate.open(keyCheck, context: Self.keyCheckContext)) == Self.keyCheckPlaintext else {
                throw .keyMismatch
            }
            return candidate
        }

        // No key check yet: a brand-new database. Records without a key check mean damage.
        guard rowCount == 0 else { throw .keyMissing }
        let key: SymmetricKey
        if let existingKey {
            key = existingKey // reuse; an existing key is never discarded silently
        } else {
            key = PayloadCipher.generateMasterKey()
            do {
                try keyStore.storeNewKey(key)
            } catch {
                throw .keychain(error)
            }
        }
        let candidate = PayloadCipher(masterKey: key)
        do {
            let sealed = try candidate.seal(Self.keyCheckPlaintext, context: Self.keyCheckContext)
            try db.prepare("INSERT OR REPLACE INTO meta(key, value) VALUES('key_check', ?)").bind(1, sealed).run()
        } catch {
            throw .database("Could not record the key check.")
        }
        return candidate
    }

    private func requireOpen() throws(RepositoryError) -> (SQLiteDatabase, PayloadCipher) {
        guard let db, let cipher else { throw .notOpen }
        return (db, cipher)
    }

    // MARK: Reading

    private static let summaryColumns = "id, created_at, last_used_at, pinned, pinned_at, payload_bytes, stored_bytes, has_thumbnail, meta"

    private func loadSummaries() throws(RepositoryError) -> OpenResult {
        let (db, cipher) = try requireOpen()
        var summaries: [ClipSummary] = []
        damagedIDs = []
        do {
            let stmt = try db.prepare("SELECT \(Self.summaryColumns) FROM items ORDER BY last_used_at DESC")
            while try stmt.step() {
                guard let idString = stmt.string(0), let id = UUID(uuidString: idString) else { continue }
                if let summary = decodeSummary(stmt, id: id, cipher: cipher) {
                    summaries.append(summary)
                } else {
                    damagedIDs.insert(id)
                }
            }
        } catch {
            throw .database(error.description)
        }
        return OpenResult(summaries: summaries, damagedRecordCount: damagedIDs.count)
    }

    private func decodeSummary(_ stmt: SQLiteDatabase.Statement, id: UUID, cipher: PayloadCipher) -> ClipSummary? {
        guard let sealed = stmt.data(8),
              let plain = try? cipher.open(sealed, context: Self.context(id, "meta")),
              let metadata = try? decoder.decode(ClipMetadata.self, from: plain)
        else { return nil }
        return ClipSummary(
            id: id,
            createdAt: Date(timeIntervalSinceReferenceDate: stmt.double(1)),
            lastUsedAt: Date(timeIntervalSinceReferenceDate: stmt.double(2)),
            isPinned: stmt.int(3) != 0,
            pinnedAt: stmt.isNull(4) ? nil : Date(timeIntervalSinceReferenceDate: stmt.double(4)),
            payloadByteCount: stmt.int(5),
            storedByteCount: stmt.int(6),
            hasThumbnail: stmt.int(7) != 0,
            metadata: metadata
        )
    }

    private func summary(for id: UUID) throws(RepositoryError) -> ClipSummary {
        let (db, cipher) = try requireOpen()
        do {
            let stmt = try db.prepare("SELECT \(Self.summaryColumns) FROM items WHERE id = ?").bind(1, id.uuidString)
            guard try stmt.step() else { throw RepositoryError.recordNotFound }
            guard let summary = decodeSummary(stmt, id: id, cipher: cipher) else { throw RepositoryError.damagedRecord }
            return summary
        } catch let error as RepositoryError {
            throw error
        } catch {
            throw .database(String(describing: error))
        }
    }

    public func payload(for id: UUID) throws(RepositoryError) -> ClipPayload {
        let (db, cipher) = try requireOpen()
        let sealed: Data
        do {
            let stmt = try db.prepare("SELECT blob FROM payloads WHERE item_id = ?").bind(1, id.uuidString)
            guard try stmt.step(), let blob = stmt.data(0) else { throw RepositoryError.recordNotFound }
            sealed = blob
        } catch let error as RepositoryError {
            throw error
        } catch {
            throw .database(String(describing: error))
        }
        guard let plain = try? cipher.open(sealed, context: Self.context(id, "payload")),
              let payload = try? decoder.decode(ClipPayload.self, from: plain) else {
            throw .damagedRecord
        }
        return payload
    }

    public func thumbnail(for id: UUID) throws(RepositoryError) -> Data? {
        let (db, cipher) = try requireOpen()
        do {
            let stmt = try db.prepare("SELECT blob FROM thumbnails WHERE item_id = ?").bind(1, id.uuidString)
            guard try stmt.step(), let blob = stmt.data(0) else { return nil }
            return try? cipher.open(blob, context: Self.context(id, "thumb"))
        } catch {
            throw .database(error.description)
        }
    }

    // MARK: Writing

    private struct StorageFull: Error {}

    public func insert(_ clip: ProcessedClip, limits: StorageLimits, now: Date = Date()) throws(RepositoryError) -> InsertOutcome {
        let (db, cipher) = try requireOpen()
        let fingerprint = cipher.fingerprint(clip.canonicalKey)
        // Encrypt a new record before taking the write lock, so pastes and thumbnails aren't
        // blocked behind AES of a large payload.
        let newID = UUID()
        do {
            let newSealed = try sealRecord(clip, id: newID, cipher: cipher)
            var replacedDamaged: UUID?
            let outcome: InsertOutcome = try db.transaction {
                let existing = try db.prepare("SELECT id FROM items WHERE fingerprint = ?").bind(1, fingerprint)
                if try existing.step(), let idString = existing.string(0), let id = UUID(uuidString: idString) {
                    if damagedIDs.contains(id) {
                        // The stored copy can't be read: replace it with this fresh one.
                        try deleteRows(db, ids: [id])
                        replacedDamaged = id
                    } else {
                        // Same content copied again: move the existing record to the top. Its payload,
                        // formatting, pin and size are kept as first saved, so a pinned formatted snippet
                        // is never replaced by a plain copy and nothing grows past the storage budget.
                        try db.prepare("UPDATE items SET last_used_at = ? WHERE id = ?")
                            .bind(1, now.timeIntervalSinceReferenceDate)
                            .bind(2, id.uuidString)
                            .run()
                        return .refreshed(try summary(for: id))
                    }
                }

                let id = newID
                let sealed = newSealed
                guard sealed.storedBytes <= limits.budgetBytes else { throw StorageFull() }

                var evicted: [UUID] = []
                // Count limit applies to unpinned records only.
                let unpinned = try db.scalarInt("SELECT COUNT(*) FROM items WHERE pinned = 0")
                if unpinned + 1 > limits.maxUnpinnedCount {
                    evicted += try evictOldestUnpinned(db, count: unpinned + 1 - limits.maxUnpinnedCount)
                }
                // Byte budget covers pins too; only unpinned records may be evicted to make room.
                guard let room = try evictToFit(db, extraBytes: sealed.storedBytes, budget: limits.budgetBytes) else { throw StorageFull() }
                evicted += room

                try db.prepare("""
                    INSERT INTO items(id, created_at, last_used_at, pinned, pinned_at, fingerprint, payload_bytes, stored_bytes, has_thumbnail, meta)
                    VALUES(?, ?, ?, 0, NULL, ?, ?, ?, ?, ?)
                    """)
                    .bind(1, id.uuidString)
                    .bind(2, clip.capturedAt.timeIntervalSinceReferenceDate)
                    .bind(3, now.timeIntervalSinceReferenceDate)
                    .bind(4, fingerprint)
                    .bind(5, clip.payload.byteCount)
                    .bind(6, sealed.storedBytes)
                    .bind(7, sealed.thumbnail == nil ? 0 : 1)
                    .bind(8, sealed.meta)
                    .run()
                try writeBlobs(db, id: id, sealed: sealed)
                return .inserted(try summary(for: id), evicted: evicted)
            }
            if let replacedDamaged { damagedIDs.remove(replacedDamaged) }
            if case .inserted(_, let evicted) = outcome {
                damagedIDs.subtract(evicted)
                if !evicted.isEmpty { compactIfNeeded(db) }
            }
            return outcome
        } catch is StorageFull {
            return .storageFull
        } catch let error as RepositoryError {
            throw error
        } catch {
            throw .database(String(describing: error))
        }
    }

    private struct SealedRecord {
        var meta: Data
        var payload: Data
        var thumbnail: Data?
        var storedBytes: Int
    }

    private func sealRecord(_ clip: ProcessedClip, id: UUID, cipher: PayloadCipher) throws -> SealedRecord {
        let meta = try cipher.seal(try encoder.encode(clip.metadata), context: Self.context(id, "meta"))
        let payload = try cipher.seal(try encoder.encode(clip.payload), context: Self.context(id, "payload"))
        let thumbnail = try clip.thumbnail.map { try cipher.seal($0, context: Self.context(id, "thumb")) }
        let stored = meta.count + payload.count + (thumbnail?.count ?? 0) + Self.rowOverheadBytes
        return SealedRecord(meta: meta, payload: payload, thumbnail: thumbnail, storedBytes: stored)
    }

    private func writeBlobs(_ db: SQLiteDatabase, id: UUID, sealed: SealedRecord) throws {
        try db.prepare("INSERT OR REPLACE INTO payloads(item_id, blob) VALUES(?, ?)").bind(1, id.uuidString).bind(2, sealed.payload).run()
        if let thumb = sealed.thumbnail {
            try db.prepare("INSERT OR REPLACE INTO thumbnails(item_id, blob) VALUES(?, ?)").bind(1, id.uuidString).bind(2, thumb).run()
        } else {
            try db.prepare("DELETE FROM thumbnails WHERE item_id = ?").bind(1, id.uuidString).run()
        }
    }

    /// Evicts the oldest unpinned records until `extraBytes` more fit in `budget`, using one
    /// running total (a single SUM, then an ordered walk) rather than re-summing per record.
    /// Returns nil when even evicting every unpinned record isn't enough; nothing is deleted then
    /// beyond what the surrounding transaction rolls back.
    private func evictToFit(_ db: SQLiteDatabase, extraBytes: Int, budget: Int) throws -> [UUID]? {
        var used = try db.scalarInt("SELECT COALESCE(SUM(stored_bytes), 0) FROM items")
        guard used + extraBytes > budget else { return [] }
        let stmt = try db.prepare("SELECT id, stored_bytes FROM items WHERE pinned = 0 ORDER BY last_used_at ASC")
        var ids: [UUID] = []
        while used + extraBytes > budget, try stmt.step() {
            guard let s = stmt.string(0), let id = UUID(uuidString: s) else { continue }
            ids.append(id)
            used -= stmt.int(1)
        }
        guard used + extraBytes <= budget else { return nil }
        try deleteRows(db, ids: ids)
        return ids
    }

    private func evictOldestUnpinned(_ db: SQLiteDatabase, count: Int) throws -> [UUID] {
        guard count > 0 else { return [] }
        let stmt = try db.prepare("SELECT id FROM items WHERE pinned = 0 ORDER BY last_used_at ASC LIMIT ?").bind(1, count)
        var ids: [UUID] = []
        while try stmt.step() {
            if let s = stmt.string(0), let id = UUID(uuidString: s) { ids.append(id) }
        }
        try deleteRows(db, ids: ids)
        return ids
    }

    private func deleteRows(_ db: SQLiteDatabase, ids: [UUID]) throws {
        let stmt = try db.prepare("DELETE FROM items WHERE id = ?")
        for id in ids {
            stmt.reset()
            stmt.bind(1, id.uuidString)
            try stmt.run()
        }
    }

    /// Reuse moves a record to the top once.
    @discardableResult
    public func markUsed(_ id: UUID, at date: Date = Date()) throws(RepositoryError) -> Bool {
        let (db, _) = try requireOpen()
        do {
            try db.prepare("UPDATE items SET last_used_at = ? WHERE id = ?").bind(1, date.timeIntervalSinceReferenceDate).bind(2, id.uuidString).run()
            return db.changes > 0
        } catch {
            throw .database(error.description)
        }
    }

    public func setPinned(_ id: UUID, pinned: Bool, at date: Date = Date()) throws(RepositoryError) {
        let (db, _) = try requireOpen()
        do {
            try db.prepare("UPDATE items SET pinned = ?, pinned_at = ? WHERE id = ?")
                .bind(1, pinned ? 1 : 0)
                .bind(2, pinned ? date.timeIntervalSinceReferenceDate : nil)
                .bind(3, id.uuidString)
                .run()
            guard db.changes > 0 else { throw RepositoryError.recordNotFound }
        } catch let error as RepositoryError {
            throw error
        } catch {
            throw .database(String(describing: error))
        }
    }

    public func delete(_ ids: [UUID]) throws(RepositoryError) {
        let (db, _) = try requireOpen()
        do {
            try db.transaction { try deleteRows(db, ids: ids) }
            damagedIDs.subtract(ids)
            compactIfNeeded(db)
        } catch {
            throw .database(String(describing: error))
        }
    }

    /// Removes every unpinned record; pins are kept.
    public func clearUnpinned() throws(RepositoryError) -> [UUID] {
        let (db, _) = try requireOpen()
        do {
            let ids: [UUID] = try db.transaction {
                let stmt = try db.prepare("SELECT id FROM items WHERE pinned = 0")
                var ids: [UUID] = []
                while try stmt.step() {
                    if let s = stmt.string(0), let id = UUID(uuidString: s) { ids.append(id) }
                }
                try db.execute("DELETE FROM items WHERE pinned = 0")
                return ids
            }
            damagedIDs.subtract(ids)
            compactIfNeeded(db, force: true)
            return ids
        } catch {
            throw .database(String(describing: error))
        }
    }

    /// Removes every record including pins. The encryption key is kept.
    public func deleteAll() throws(RepositoryError) {
        let (db, _) = try requireOpen()
        do {
            try db.transaction { try db.execute("DELETE FROM items") }
            damagedIDs = []
            compactIfNeeded(db, force: true)
        } catch {
            throw .database(String(describing: error))
        }
    }

    /// Applies retention, count and storage limits to unpinned records.
    public func prune(limits: StorageLimits, now: Date = Date()) throws(RepositoryError) -> [UUID] {
        let (db, _) = try requireOpen()
        do {
            let removed: [UUID] = try db.transaction {
                var removed: [UUID] = []
                if let retention = limits.retention {
                    let cutoff = now.addingTimeInterval(-retention).timeIntervalSinceReferenceDate
                    let stmt = try db.prepare("SELECT id FROM items WHERE pinned = 0 AND last_used_at < ?").bind(1, cutoff)
                    var ids: [UUID] = []
                    while try stmt.step() {
                        if let s = stmt.string(0), let id = UUID(uuidString: s) { ids.append(id) }
                    }
                    try deleteRows(db, ids: ids)
                    removed += ids
                }
                let unpinned = try db.scalarInt("SELECT COUNT(*) FROM items WHERE pinned = 0")
                if unpinned > limits.maxUnpinnedCount {
                    removed += try evictOldestUnpinned(db, count: unpinned - limits.maxUnpinnedCount)
                }
                // Over budget (e.g. the limit was lowered): remove the oldest unpinned records that
                // fit within it; if pins alone exceed it, remove all unpinned but never pins.
                if let fit = try evictToFit(db, extraBytes: 0, budget: limits.budgetBytes) {
                    removed += fit
                } else {
                    let stmt = try db.prepare("SELECT id FROM items WHERE pinned = 0")
                    var ids: [UUID] = []
                    while try stmt.step() {
                        if let s = stmt.string(0), let id = UUID(uuidString: s) { ids.append(id) }
                    }
                    try deleteRows(db, ids: ids)
                    removed += ids
                }
                return removed
            }
            damagedIDs.subtract(removed)
            if !removed.isEmpty { compactIfNeeded(db) }
            return removed
        } catch {
            throw .database(String(describing: error))
        }
    }

    public func usage() throws(RepositoryError) -> Usage {
        let (db, _) = try requireOpen()
        do {
            let stmt = try db.prepare("""
                SELECT COALESCE(SUM(stored_bytes), 0),
                       COALESCE(SUM(CASE WHEN pinned = 0 THEN 1 ELSE 0 END), 0),
                       COALESCE(SUM(CASE WHEN pinned = 1 THEN 1 ELSE 0 END), 0),
                       COALESCE(SUM(CASE WHEN pinned = 1 THEN stored_bytes ELSE 0 END), 0)
                FROM items
                """)
            _ = try stmt.step()
            let pageCount = try db.scalarInt("PRAGMA page_count")
            let pageSize = try db.scalarInt("PRAGMA page_size")
            let walURL = URL(filePath: databaseURL.path + "-wal")
            let walBytes = (try? walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Usage(storedBytes: stmt.int(0), fileBytes: pageCount * pageSize + walBytes, unpinnedCount: stmt.int(1), pinnedCount: stmt.int(2), pinnedBytes: stmt.int(3))
        } catch {
            throw .database(error.description)
        }
    }

    public var damagedRecordCount: Int { damagedIDs.count }

    /// Deletes records that could not be decrypted.
    public func removeDamagedRecords() throws(RepositoryError) -> Int {
        let ids = Array(damagedIDs)
        try delete(ids)
        return ids.count
    }

    /// Explicit, user-confirmed reset: deletes the database files and the key, then starts fresh.
    public func resetEverything() throws(RepositoryError) {
        db?.close()
        db = nil
        cipher = nil
        damagedIDs = []
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if fm.fileExists(atPath: path) {
                do { try fm.removeItem(atPath: path) } catch { throw .database("Could not remove the history file.") }
            }
        }
        do {
            try keyStore.deleteKey()
        } catch {
            throw .keychain(error)
        }
    }

    public func close() {
        if let db {
            try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            db.close()
        }
        db = nil
        cipher = nil
    }

    /// Returns free pages to the file system so the database does not grow without bound.
    /// Small amounts of free space are left for the next inserts to reuse (vacuuming after every
    /// eviction would shrink and regrow the file on each capture); explicit clears compact fully.
    private func compactIfNeeded(_ db: SQLiteDatabase, force: Bool = false) {
        guard let free = try? db.scalarInt("PRAGMA freelist_count"),
              let pages = try? db.scalarInt("PRAGMA page_count"),
              let pageSize = try? db.scalarInt("PRAGMA page_size") else { return }
        let threshold = max((16 * 1024 * 1024) / max(pageSize, 1), pages / 5)
        guard force ? free > 0 : free > threshold else { return }
        try? db.execute("PRAGMA incremental_vacuum")
        try? db.execute(force ? "PRAGMA wal_checkpoint(TRUNCATE)" : "PRAGMA wal_checkpoint(PASSIVE)")
    }

    static func context(_ id: UUID, _ field: String) -> String {
        "item:\(id.uuidString):\(field):v1"
    }
}
