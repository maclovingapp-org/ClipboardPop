import AppKit
import Foundation
import Testing
@testable import ClipboardPopCore

/// Large and hostile input. Time limits are generous (they catch quadratic work, not slow Macs).
@Suite("Stress", .serialized)
struct StressTests {
    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let elapsed = try ContinuousClock().measure(body)
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }

    private func accepted(_ reps: [(String, Data)]) -> ProcessedClip? {
        let snap = RawSnapshot(items: [ClipPasteboardItem(representations: reps.map { ClipRepresentation(type: $0.0, data: $0.1) })],
                               changeCount: 1, capturedAt: Date(), source: .unknown)
        if case .accepted(let clip) = ClipProcessor.process(snap, policy: CapturePolicy()) { return clip }
        return nil
    }

    @Test(arguments: [
        "<script></script>", "<", "<br", "<head", "&amp;", "<b>", "</p", "<style>x",
    ])
    func hostileHTMLIsLinear(_ unit: String) {
        // Any web page can put HTML without plain text on the clipboard.
        let html = Data(String(repeating: unit, count: 60_000 / unit.utf8.count).utf8)
        let ms = milliseconds { _ = TextAnalysis.plainText(fromHTML: html) }
        print("HTML \(unit) \(html.count) bytes: \(ms) ms")
        #expect(ms < 400)
    }

    @Test func htmlTextKeepsItsMeaning() {
        func text(_ html: String) -> String? { TextAnalysis.plainText(fromHTML: Data(html.utf8)) }
        #expect(text("<HEAD><title>x</title></HEAD><p>One</p><p>Two<br/>Three</p>") == "One\nTwo\nThree")
        #expect(text("<header>Kept</header><script>var a = '<b>'</script> &lt;b&gt; &amp;lt; 1 <> 2") == "Kept <b> &lt; 1 <> 2")
        #expect(text("a <b>bold</b> &nbsp;é🦊 & b < c") == "a bold  é🦊 & b < c")
        #expect(text("<style>p{}</style>") == nil)
    }

    @Test func htmlCutInsideACharacterStaysUTF8() throws {
        // The 1 MB limit falls inside a multi-byte character.
        let html = Data(("x<p>" + String(repeating: "é", count: 600_000)).utf8)
        let odd = Data("y".utf8) + html
        for data in [html, odd] {
            let text = try #require(TextAnalysis.plainText(fromHTML: data))
            #expect(!text.contains("Ã"))
            #expect(text.hasSuffix("é"))
        }
    }

    @Test func stackedCombiningMarksStayBounded() throws {
        // One visible character can carry any number of combining marks.
        let text = String(repeating: "a" + String(repeating: "\u{0301}", count: 20_000), count: 40)
        let clip = try #require(accepted([(PasteboardTypes.plainText, Data(text.utf8))]))
        print("marks: preview \(clip.metadata.previewText.utf8.count) search \(clip.metadata.searchText.utf8.count)")
        #expect(clip.metadata.previewText.utf8.count < 50_000)
        #expect(clip.metadata.searchText.utf8.count < 100_000)
        #expect(clip.payload.items[0].data(for: PasteboardTypes.plainText)?.count == text.utf8.count) // nothing lost
    }

    @Test func largeTextIsProcessedQuickly() throws {
        let text = String(repeating: "The quick brown fox — ünïcode 🦊 line\n", count: 400_000)
        let data = Data(text.utf8)
        let ms = milliseconds { #expect(accepted([(PasteboardTypes.plainText, data)]) != nil) }
        print("text \(data.count) bytes: \(ms) ms")
        #expect(ms < 5000)
    }

    @Test func fullHistory() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let keys = InMemoryKeyStore()
        let limits = StorageLimits(maxUnpinnedCount: 1000, retention: nil, budgetBytes: 1_000_000_000, payloadCapBytes: 20_000_000)
        let clock = ContinuousClock()
        var repo = HistoryRepository(directory: dir.url, keyStore: keys)
        _ = try await repo.open()
        let body = String(repeating: "lorem ipsum dolor sit amet ", count: 160)
        for i in 0..<1000 { _ = try await repo.insert(Fixtures.textClip("item \(i) \(body)"), limits: limits, now: Date(timeIntervalSinceReferenceDate: Double(i))) }
        let started = clock.now
        for i in 1000..<1200 { _ = try await repo.insert(Fixtures.textClip("item \(i) \(body)"), limits: limits, now: Date(timeIntervalSinceReferenceDate: Double(i))) }
        print("insert into a full history: \((clock.now - started) / 200)")
        await repo.close()

        repo = HistoryRepository(directory: dir.url, keyStore: keys)
        let opening = clock.now
        let opened = try await repo.open()
        print("open 1,000 records: \(clock.now - opening)")
        #expect(opened.summaries.count == 1000)
        #expect(opened.damagedRecordCount == 0)
        #expect(opened.summaries.first?.metadata.previewText.hasPrefix("item 1199") == true)
        let entries = opened.summaries.map(SearchEntry.init)
        let searching = clock.now
        for _ in 0..<50 { _ = SearchEngine.search(entries, query: "ipsum 777", filter: .all) }
        print("search 1,000 records: \((clock.now - searching) / 50)")
        #expect(SearchEngine.search(entries, query: "ipsum 777", filter: .all)?.count == 1)
    }

    @Test func concurrentUseKeepsEveryRecordReadable() async throws {
        let dir = TempDirectory(); defer { dir.remove() }
        let repo = HistoryRepository(directory: dir.url, keyStore: InMemoryKeyStore())
        _ = try await repo.open()
        let limits = StorageLimits(maxUnpinnedCount: 50, retention: nil, budgetBytes: 100_000_000, payloadCapBytes: 20_000_000)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<300 {
                group.addTask {
                    guard case .inserted(let summary, _) = try await repo.insert(Fixtures.textClip("clip \(i)"), limits: limits) else { return }
                    if i % 10 == 0 { try? await repo.setPinned(summary.id, pinned: true) }
                    if i % 7 == 0 { try await repo.delete([summary.id]) }
                    _ = try? await repo.payload(for: summary.id)
                }
            }
            try await group.waitForAll()
        }
        let result = try await repo.open()
        #expect(result.damagedRecordCount == 0)
        #expect(result.summaries.filter { !$0.isPinned }.count <= 50)
        for summary in result.summaries { _ = try await repo.payload(for: summary.id) }
    }
}

/// Apps often write a password first and its "concealed" marker a moment later, without a new change count.
@MainActor
@Suite("Late privacy markers")
struct LateMarkerTests {
    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let marker: String
        init(marker: String) { self.marker = marker }
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            pasteboard?.addTypes([NSPasteboard.PasteboardType(marker)], owner: nil)
            item.setString("hunter2", forType: type)
        }
    }

    @Test(arguments: [(PasteboardTypes.concealed, CaptureSkipReason.concealed), (PasteboardTypes.transient, .transient)])
    func markerAddedDuringTheReadIsHonoured(_ marker: String, _ reason: CaptureSkipReason) {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.clearContents()
        let item = NSPasteboardItem()
        let provider = Provider(marker: marker)
        item.setDataProvider(provider, forTypes: [.string])
        pb.writeObjects([item])
        let outcome = PasteboardSnapshotReader.read(from: pb, expectedChangeCount: pb.changeCount, policy: CapturePolicy(), context: .none)
        guard case .skipped(let actual) = outcome else { Issue.record("a password was captured"); return }
        #expect(actual == reason)
    }
}
