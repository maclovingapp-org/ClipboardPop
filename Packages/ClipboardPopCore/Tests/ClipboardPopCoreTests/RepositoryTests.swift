import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import ClipboardPopCore

@Suite("History repository")
struct RepositoryTests {
    private func makeRepo(_ dir: TempDirectory, key: InMemoryKeyStore = InMemoryKeyStore()) -> HistoryRepository {
        HistoryRepository(directory: dir.url, keyStore: key)
    }

    @Test func freshOpenCreatesKeyAndEmptyHistory() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        let repo = makeRepo(dir, key: keys)
        let result = try await repo.open()
        #expect(result.summaries.isEmpty)
        #expect(try keys.loadKey() != nil)
    }

    @Test func persistsAcrossReopenWithPins() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        var repo = makeRepo(dir, key: keys)
        _ = try await repo.open()
        guard case .inserted(let first, _) = try await repo.insert(Fixtures.textClip("first"), limits: Fixtures.generous) else { Issue.record(); return }
        _ = try await repo.insert(Fixtures.textClip("second"), limits: Fixtures.generous, now: Date().addingTimeInterval(1))
        try await repo.setPinned(first.id, pinned: true)
        await repo.close()

        repo = makeRepo(dir, key: keys)
        let reopened = try await repo.open()
        #expect(reopened.summaries.map(\.metadata.previewText) == ["second", "first"])
        #expect(reopened.summaries.last?.isPinned == true)
        #expect(try await repo.payload(for: first.id).plainText == "first")
    }

    @Test func duplicateMovesToTopAndKeepsPin() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let t0 = Date()
        guard case .inserted(let a, _) = try await repo.insert(Fixtures.textClip("alpha"), limits: Fixtures.generous, now: t0) else { Issue.record(); return }
        try await repo.setPinned(a.id, pinned: true)
        _ = try await repo.insert(Fixtures.textClip("beta"), limits: Fixtures.generous, now: t0.addingTimeInterval(1))
        let outcome = try await repo.insert(Fixtures.textClip("alpha"), limits: Fixtures.generous, now: t0.addingTimeInterval(2))
        guard case .refreshed(let refreshed) = outcome else { Issue.record("expected refresh"); return }
        #expect(refreshed.id == a.id)
        #expect(refreshed.isPinned)
        let all = try await repo.open().summaries
        #expect(all.count == 2)
        #expect(all.first?.id == a.id)
    }

    @Test func distinctContentIsNotMerged() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        _ = try await repo.insert(Fixtures.textClip("Hello"), limits: Fixtures.generous)
        _ = try await repo.insert(Fixtures.textClip("hello"), limits: Fixtures.generous)
        _ = try await repo.insert(Fixtures.textClip("Hello "), limits: Fixtures.generous)
        #expect(try await repo.open().summaries.count == 3)
    }

    @Test func countLimitEvictsOldestUnpinnedOnly() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let limits = StorageLimits(maxUnpinnedCount: 3, retention: nil, budgetBytes: 100_000_000, payloadCapBytes: 20_000_000)
        let t0 = Date()
        guard case .inserted(let pinned, _) = try await repo.insert(Fixtures.textClip("pinned"), limits: limits, now: t0) else { Issue.record(); return }
        try await repo.setPinned(pinned.id, pinned: true)
        for i in 1...5 {
            _ = try await repo.insert(Fixtures.textClip("item \(i)"), limits: limits, now: t0.addingTimeInterval(Double(i)))
        }
        let all = try await repo.open().summaries
        #expect(all.filter { !$0.isPinned }.map(\.metadata.previewText) == ["item 5", "item 4", "item 3"])
        #expect(all.contains { $0.id == pinned.id })
    }

    @Test func retentionKeepsPins() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let now = Date()
        let old = now.addingTimeInterval(-10 * 86_400)
        guard case .inserted(let oldPinned, _) = try await repo.insert(Fixtures.textClip("old pinned", at: old), limits: Fixtures.generous, now: old) else { Issue.record(); return }
        try await repo.setPinned(oldPinned.id, pinned: true)
        _ = try await repo.insert(Fixtures.textClip("old", at: old), limits: Fixtures.generous, now: old)
        _ = try await repo.insert(Fixtures.textClip("fresh"), limits: Fixtures.generous, now: now)
        let limits = StorageLimits(maxUnpinnedCount: 200, retention: 7 * 86_400, budgetBytes: 100_000_000, payloadCapBytes: 20_000_000)
        let removed = try await repo.prune(limits: limits, now: now)
        #expect(removed.count == 1)
        let remaining = try await repo.open().summaries.map(\.metadata.previewText)
        #expect(Set(remaining) == ["old pinned", "fresh"])
    }

    @Test func storageBudgetNeverDiscardsPins() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let big = String(repeating: "x", count: 40_000)
        let limits = StorageLimits(maxUnpinnedCount: 100, retention: nil, budgetBytes: 100_000, payloadCapBytes: 20_000_000)
        guard case .inserted(let a, _) = try await repo.insert(Fixtures.textClip(big + "a"), limits: limits) else { Issue.record(); return }
        try await repo.setPinned(a.id, pinned: true)
        guard case .inserted(let b, _) = try await repo.insert(Fixtures.textClip(big + "b"), limits: limits) else { Issue.record(); return }
        try await repo.setPinned(b.id, pinned: true)
        // A third large record cannot fit without discarding pins → skipped.
        let outcome = try await repo.insert(Fixtures.textClip(big + "c"), limits: limits)
        guard case .storageFull = outcome else { Issue.record("expected storageFull"); return }
        #expect(try await repo.open().summaries.count == 2)

        // Unpin one: now an unpinned record can be evicted to make room.
        try await repo.setPinned(b.id, pinned: false)
        guard case .inserted(_, let evicted) = try await repo.insert(Fixtures.textClip(big + "d"), limits: limits) else { Issue.record(); return }
        #expect(evicted == [b.id])
        let usage = try await repo.usage()
        #expect(usage.storedBytes <= limits.budgetBytes)
    }

    @Test func clearUnpinnedRemovesPayloadsAndThumbnails() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        guard case .inserted(let keep, _) = try await repo.insert(Fixtures.textClip("keep"), limits: Fixtures.generous) else { Issue.record(); return }
        try await repo.setPinned(keep.id, pinned: true)
        guard case .inserted(let image, _) = try await repo.insert(Fixtures.imageClip(), limits: Fixtures.generous) else { Issue.record(); return }
        #expect(image.hasThumbnail)
        #expect(try await repo.thumbnail(for: image.id) != nil)
        _ = try await repo.insert(Fixtures.textClip("drop"), limits: Fixtures.generous)

        let removed = try await repo.clearUnpinned()
        #expect(removed.count == 2)
        #expect(try await repo.open().summaries.map(\.id) == [keep.id])
        #expect(rowCount(dir, "payloads") == 1)
        #expect(rowCount(dir, "thumbnails") == 0)

        try await repo.deleteAll()
        #expect(try await repo.open().summaries.isEmpty)
        #expect(rowCount(dir, "payloads") == 0)
    }

    @Test func persistedFilesContainNoPlaintext() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let secret = "SYNTHETIC-TEST-SECRET-7f3a91"
        let source = SourceAttribution(bundleID: "com.example.SyntheticSource", name: "SyntheticSourceApp", confidence: .explicit)
        _ = try await repo.insert(Fixtures.textClip("token \(secret) here", source: source), limits: Fixtures.generous)
        let fileSnapshot = RawSnapshot(
            items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.fileURL, data: Data("file:///tmp/SyntheticSecretFileName.txt".utf8))])],
            changeCount: 2, capturedAt: Date(), source: .unknown)
        guard case .accepted(let fileClip) = ClipProcessor.process(fileSnapshot, policy: CapturePolicy()) else { Issue.record(); return }
        _ = try await repo.insert(fileClip, limits: Fixtures.generous)
        _ = try await repo.insert(Fixtures.textClip("https://synthetic-secret-host.example/path"), limits: Fixtures.generous)

        let bytes = rawDatabaseBytes(in: dir.url)
        #expect(!bytes.isEmpty)
        for needle in [secret, "SyntheticSourceApp", "com.example.SyntheticSource", "SyntheticSecretFileName", "synthetic-secret-host", "token "] {
            #expect(bytes.range(of: Data(needle.utf8)) == nil, "found plaintext: \(needle)")
            #expect(bytes.range(of: needle.data(using: .utf16LittleEndian)!) == nil)
        }
        await repo.close()
        let afterClose = rawDatabaseBytes(in: dir.url)
        #expect(afterClose.range(of: Data(secret.utf8)) == nil)
    }

    @Test func filesAreOwnerOnly() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        _ = try await repo.insert(Fixtures.textClip("x"), limits: Fixtures.generous)
        let fm = FileManager.default
        let dirMode = try fm.attributesOfItem(atPath: dir.url.path)[.posixPermissions] as? Int
        let dbMode = try fm.attributesOfItem(atPath: dir.url.appending(path: "History.sqlite").path)[.posixPermissions] as? Int
        #expect(dirMode == 0o700)
        #expect(dbMode == 0o600)
        if let walMode = try? fm.attributesOfItem(atPath: dir.url.appending(path: "History.sqlite-wal").path)[.posixPermissions] as? Int {
            #expect(walMode & 0o077 == 0)
        }
    }

    @Test func missingKeyIsReportedNotTreatedAsEmpty() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir, key: InMemoryKeyStore())
        _ = try await repo.open()
        _ = try await repo.insert(Fixtures.textClip("x"), limits: Fixtures.generous)
        await repo.close()

        let lostKey = makeRepo(dir, key: InMemoryKeyStore())
        await #expect(throws: RepositoryError.keyMissing) { try await lostKey.open() }
        // The database is untouched: a later open with the right key still works.
        #expect(rawDatabaseBytes(in: dir.url).count > 0)
    }

    @Test func wrongKeyIsReported() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        await repo.close()
        let other = makeRepo(dir, key: InMemoryKeyStore(key: SymmetricKey(size: .bits256)))
        await #expect(throws: RepositoryError.keyMismatch) { try await other.open() }
    }

    @Test func lockedKeychainPausesWithoutPlaintextFallback() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        keys.simulateFailure(.interactionNotAllowed)
        let repo = makeRepo(dir, key: keys)
        await #expect(throws: RepositoryError.keychain(.interactionNotAllowed)) { try await repo.open() }
        await #expect(throws: RepositoryError.notOpen) { try await repo.insert(Fixtures.textClip("x"), limits: Fixtures.generous) }
        keys.simulateFailure(nil)
        #expect(try await repo.open().summaries.isEmpty)
    }

    @Test func damagedRecordIsSkippedAndRemovable() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        var repo = makeRepo(dir, key: keys)
        _ = try await repo.open()
        guard case .inserted(let bad, _) = try await repo.insert(Fixtures.textClip("bad"), limits: Fixtures.generous) else { Issue.record(); return }
        _ = try await repo.insert(Fixtures.textClip("good"), limits: Fixtures.generous)
        await repo.close()
        execute(dir, "UPDATE items SET meta = x'0102030405' WHERE id = '\(bad.id.uuidString)'")

        repo = makeRepo(dir, key: keys)
        let result = try await repo.open()
        #expect(result.summaries.map(\.metadata.previewText) == ["good"])
        #expect(result.damagedRecordCount == 1)
        #expect(try await repo.removeDamagedRecords() == 1)
        #expect(try await repo.open().damagedRecordCount == 0)
    }

    @Test func corruptDatabaseFileIsReported() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        try Data(repeating: 0xAB, count: 8192).write(to: dir.url.appending(path: "History.sqlite"))
        let repo = makeRepo(dir)
        await #expect(throws: RepositoryError.corruptDatabase) { try await repo.open() }
    }

    @Test func newerSchemaIsRefused() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        await repo.close()
        execute(dir, "PRAGMA user_version = 99")
        await #expect(throws: RepositoryError.newerSchema(99)) { try await makeRepo(dir).open() }
    }

    @Test func migrationsApplyInOrderAndFailedStepRollsBack() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        // v1 → v2 adds a column; reopening with v1+v2 upgrades an existing v1 database.
        let v2 = Migration(version: 2, statements: ["ALTER TABLE items ADD COLUMN extra INTEGER NOT NULL DEFAULT 0"])
        var repo = makeRepo(dir, key: keys)
        _ = try await repo.open()
        _ = try await repo.insert(Fixtures.textClip("survives upgrade"), limits: Fixtures.generous)
        await repo.close()
        repo = HistoryRepository(directory: dir.url, keyStore: keys, migrations: Schema.migrations + [v2])
        #expect(try await repo.open().summaries.map(\.metadata.previewText) == ["survives upgrade"])
        await repo.close()
        #expect(userVersion(dir) == 2)

        // A failing v3 leaves the database at v2 with data intact.
        let v3 = Migration(version: 3, statements: ["CREATE TABLE extra_table(x)", "THIS IS NOT SQL"])
        repo = HistoryRepository(directory: dir.url, keyStore: keys, migrations: Schema.migrations + [v2, v3])
        await #expect(throws: RepositoryError.self) { try await repo.open() }
        #expect(userVersion(dir) == 2)
        #expect(tableExists(dir, "extra_table") == false)
        repo = HistoryRepository(directory: dir.url, keyStore: keys, migrations: Schema.migrations + [v2])
        #expect(try await repo.open().summaries.count == 1)
    }

    @Test func resetRemovesDatabaseAndKey() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        let repo = makeRepo(dir, key: keys)
        _ = try await repo.open()
        _ = try await repo.insert(Fixtures.textClip("x"), limits: Fixtures.generous)
        try await repo.resetEverything()
        #expect(try keys.loadKey() == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "History.sqlite").path))
        #expect(try await repo.open().summaries.isEmpty)
    }

    @Test func databaseDoesNotGrowWithoutBound() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = makeRepo(dir)
        _ = try await repo.open()
        let limits = StorageLimits(maxUnpinnedCount: 20, retention: nil, budgetBytes: 100_000_000, payloadCapBytes: 20_000_000)
        let chunk = String(repeating: "lorem ipsum ", count: 4000)
        var sizes: [Int] = []
        for round in 0..<6 {
            for i in 0..<40 {
                _ = try await repo.insert(Fixtures.textClip("\(round)-\(i) " + chunk), limits: limits)
            }
            sizes.append(try await repo.usage().fileBytes)
        }
        // After the first round reaches the 20-record steady state, file size stays flat.
        let steady = sizes.dropFirst(2)
        #expect(steady.max()! < steady.min()! * 2, "sizes: \(sizes)")
        #expect(try await repo.open().summaries.count == 20)
    }

    // MARK: Helpers

    private func withDB(_ dir: TempDirectory, _ body: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        guard sqlite3_open(dir.url.appending(path: "History.sqlite").path, &db) == SQLITE_OK, let db else { return }
        body(db)
        sqlite3_close(db)
    }

    private func execute(_ dir: TempDirectory, _ sql: String) {
        withDB(dir) { db in sqlite3_exec(db, sql, nil, nil, nil) }
    }

    private func scalar(_ dir: TempDirectory, _ sql: String) -> Int {
        var value = -1
        withDB(dir) { db in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW {
                value = Int(sqlite3_column_int64(stmt, 0))
            }
            sqlite3_finalize(stmt)
        }
        return value
    }

    private func rowCount(_ dir: TempDirectory, _ table: String) -> Int { scalar(dir, "SELECT COUNT(*) FROM \(table)") }
    private func userVersion(_ dir: TempDirectory) -> Int { scalar(dir, "PRAGMA user_version") }
    private func tableExists(_ dir: TempDirectory, _ name: String) -> Bool {
        scalar(dir, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='\(name)'") > 0
    }
}
