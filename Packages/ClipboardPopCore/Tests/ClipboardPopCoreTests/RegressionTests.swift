import AppKit
import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import ClipboardPopCore

/// Regressions for issues found in the performance/correctness audit.
@Suite("Audit regressions")
struct RegressionTests {
    private func clip(_ reps: [(String, Data)], policy: CapturePolicy = CapturePolicy(skipLikelySecrets: false)) -> ProcessedClip? {
        let snap = RawSnapshot(items: [ClipPasteboardItem(representations: reps.map { ClipRepresentation(type: $0.0, data: $0.1) })],
                               changeCount: 1, capturedAt: Date(), source: .unknown)
        if case .accepted(let c) = ClipProcessor.process(snap, policy: policy) { return c }
        return nil
    }

    @Test func plainRecopyKeepsPinnedFormatting() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = HistoryRepository(directory: dir.url, keyStore: InMemoryKeyStore())
        _ = try await repo.open()
        let rtf = Data(#"{\rtf1\ansi {\b Hello} world}"#.utf8)
        let rich = try #require(clip([(PasteboardTypes.plainText, Data("Hello world".utf8)), (PasteboardTypes.rtf, rtf)]))
        guard case .inserted(let pinned, _) = try await repo.insert(rich, limits: Fixtures.generous) else { Issue.record(); return }
        try await repo.setPinned(pinned.id, pinned: true)

        let plain = try #require(clip([(PasteboardTypes.plainText, Data("Hello world".utf8))]))
        guard case .refreshed(let refreshed) = try await repo.insert(plain, limits: Fixtures.generous, now: Date().addingTimeInterval(5)) else {
            Issue.record("expected refresh"); return
        }
        #expect(refreshed.id == pinned.id)
        #expect(refreshed.isPinned)
        #expect(refreshed.kind == .richText)
        #expect(try await repo.payload(for: pinned.id).items[0].data(for: PasteboardTypes.rtf) == rtf)
    }

    @Test func evictionRemovesOnlyWhatIsNeeded() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = HistoryRepository(directory: dir.url, keyStore: InMemoryKeyStore())
        _ = try await repo.open()
        let limits = StorageLimits(maxUnpinnedCount: 1000, retention: nil, budgetBytes: 120_000, payloadCapBytes: 20_000_000)
        let t0 = Date()
        var ids: [UUID] = []
        for i in 0..<20 {
            guard case .inserted(let s, _) = try await repo.insert(Fixtures.textClip("small \(i) " + String(repeating: "x", count: 2000)), limits: limits,
                                                                     now: t0.addingTimeInterval(Double(i))) else { Issue.record(); return }
            ids.append(s.id)
        }
        let before = try await repo.usage().storedBytes
        let big = Fixtures.textClip("big " + String(repeating: "y", count: 40_000))
        guard case .inserted(_, let evicted) = try await repo.insert(big, limits: limits, now: t0.addingTimeInterval(100)) else { Issue.record(); return }
        #expect(!evicted.isEmpty)
        #expect(evicted == Array(ids.prefix(evicted.count))) // oldest first, contiguous
        let after = try await repo.usage().storedBytes
        #expect(after <= limits.budgetBytes)
        // Removing one fewer record would not have been enough.
        #expect(after - (before - evicted.count * (before / 20)) < 60_000)
    }

    @Test func damagedRowIsReplacedByFreshCopy() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        var repo = HistoryRepository(directory: dir.url, keyStore: keys)
        _ = try await repo.open()
        guard case .inserted(let bad, _) = try await repo.insert(Fixtures.textClip("same text"), limits: Fixtures.generous) else { Issue.record(); return }
        await repo.close()
        var db: OpaquePointer?
        sqlite3_open(dir.url.appending(path: "History.sqlite").path, &db)
        sqlite3_exec(db, "UPDATE items SET meta = x'00' WHERE id = '\(bad.id.uuidString)'", nil, nil, nil)
        sqlite3_close(db)
        repo = HistoryRepository(directory: dir.url, keyStore: keys)
        #expect(try await repo.open().damagedRecordCount == 1)
        guard case .inserted(let fresh, _) = try await repo.insert(Fixtures.textClip("same text"), limits: Fixtures.generous) else {
            Issue.record("expected a fresh insert replacing the damaged row"); return
        }
        #expect(fresh.metadata.previewText == "same text")
        #expect(await repo.damagedRecordCount == 0)
    }

    @Test func imageWithURLIsAnImageItem() throws {
        let png = Fixtures.png(width: 120, height: 80)
        let c = try #require(clip([(PasteboardTypes.png, png), (PasteboardTypes.url, Data("https://example.com/cat.png".utf8))]))
        #expect(c.metadata.kind == .image)
        #expect(c.thumbnail != nil)
        #expect(c.payload.items[0].data(for: PasteboardTypes.url) != nil) // URL kept as a companion
    }

    @Test func tiffConversionMakesThumbnailFromSingleDecode() throws {
        let tiff = Fixtures.image(width: 900, height: 600, alpha: false, type: .tiff)
        let c = try #require(clip([(PasteboardTypes.tiff, tiff)]))
        let thumb = try #require(c.thumbnail)
        let inspection = try ImageProcessing.inspect(thumb, maxPixels: .max, maxDimension: .max)
        #expect(max(inspection.pixelWidth, inspection.pixelHeight) == ImageProcessing.thumbnailMaxPixelSize)
        #expect(c.payload.items[0].types == [PasteboardTypes.png])
    }

    @Test func compressedTIFFIsOfferedOnPaste() throws {
        let png = Fixtures.png(width: 400, height: 300)
        let tiff = try #require(ImageProcessing.tiffData(fromPNG: png))
        #expect(try ImageProcessing.inspect(tiff, maxPixels: .max, maxDimension: .max).pixelWidth == 400)
        #expect(tiff.count < 400 * 300 * 4 / 2) // LZW, not raw
    }

    @MainActor @Test func textCopyDoesNotReadAttachedImage() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString("A1\tB1", forType: .string)
        item.setData(Fixtures.image(width: 50, height: 50, alpha: false, type: .tiff), forType: .tiff)
        pb.writeObjects([item])
        guard case .snapshot(let snap) = PasteboardSnapshotReader.read(from: pb, expectedChangeCount: pb.changeCount, policy: CapturePolicy(), context: .none) else {
            Issue.record(); return
        }
        #expect(snap.items[0].types == [PasteboardTypes.plainText])
    }
}
