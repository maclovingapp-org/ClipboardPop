import AppKit
import ClipboardPopCore
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// `ClipboardPop --benchmark` measures the real Release code paths against synthetic fixtures in
/// a temporary directory with an in-memory key. It never opens live history or the Keychain.
enum Benchmark {
    static func runAndExit() {
        Task.detached(priority: .userInitiated) {
            let data = await run()
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
            exit(0)
        }
    }

    nonisolated private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    nonisolated private static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))]
    }

    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    nonisolated static func run() async -> Data {
        let clock = ContinuousClock()
        let root = FileManager.default.temporaryDirectory.appending(path: "ClipboardPopBenchmark-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var report: [String: Any] = [
            "version": AppInfo.version,
            "machine": machine(),
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "footprintAtStartMB": footprintMB(),
        ]

        // Text-heavy fixture: 1,000 records of mixed lengths and scripts.
        let keys = InMemoryKeyStore()
        var repo = HistoryRepository(directory: root.appending(path: "text"), keyStore: keys)
        _ = try? await repo.open()
        let limits = StorageLimits(maxUnpinnedCount: 1000, retention: nil, budgetBytes: 250_000_000, payloadCapBytes: 20_000_000)
        let samples = ["Meeting notes: bring the quarterly report.", "আমার সোনার বাংলা, আমি তোমায় ভালোবাসি। ", "func render() { return view.body }\n", "https://developer.apple.com/documentation/appkit/nspasteboard?language=swift", "Café résumé naïve — “quotes” ✨👩🏽‍💻 "]
        var insertTimes: [Double] = []
        for i in 0..<1000 {
            let base = samples[i % samples.count]
            let text = "#\(i) " + String(repeating: base, count: 1 + (i % 40))
            let snapshot = RawSnapshot(items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.plainText, data: Data(text.utf8))])], changeCount: i, capturedAt: Date(), source: .unknown)
            guard case .accepted(let clip) = ClipProcessor.process(snapshot, policy: CapturePolicy(skipLikelySecrets: false)) else { continue }
            let start = clock.now
            _ = try? await repo.insert(clip, limits: limits)
            insertTimes.append(ms(clock.now - start))
        }
        report["textInsertMedianMs"] = percentile(insertTimes, 0.5)
        report["textInsertP95Ms"] = percentile(insertTimes, 0.95)
        await repo.close()

        repo = HistoryRepository(directory: root.appending(path: "text"), keyStore: keys)
        var start = clock.now
        let opened = (try? await repo.open())?.summaries ?? []
        report["openAndDecrypt1000Ms"] = ms(clock.now - start)
        report["recordCount"] = opened.count

        start = clock.now
        let entries = opened.map(SearchEntry.init(summary:))
        report["buildSearchIndexMs"] = ms(clock.now - start)
        var searchTimes: [Double] = []
        for query in ["meeting", "বাংলা", "render body", "cafe resume", "developer apple", "#999", "zzz-no-match", "quarterly report", "✨", "swift"] {
            for _ in 0..<5 {
                let s = clock.now
                _ = SearchEngine.search(entries, query: query, filter: .all)
                searchTimes.append(ms(clock.now - s))
            }
        }
        report["search1000MedianMs"] = percentile(searchTimes, 0.5)
        report["search1000P95Ms"] = percentile(searchTimes, 0.95)
        report["footprintAfterTextLoadMB"] = footprintMB()
        if let usage = try? await repo.usage() { report["textDatabaseBytes"] = usage.fileBytes }
        await repo.close()

        // Image-heavy fixture: 40 screenshots-sized PNGs.
        let imageRepo = HistoryRepository(directory: root.appending(path: "images"), keyStore: InMemoryKeyStore())
        _ = try? await imageRepo.open()
        var imageTimes: [Double] = []
        for i in 0..<40 {
            let png = syntheticPNG(width: 2560, height: 1600, seed: i)
            let snapshot = RawSnapshot(items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.png, data: png)])], changeCount: i, capturedAt: Date(), source: .unknown)
            let s = clock.now
            if case .accepted(let clip) = ClipProcessor.process(snapshot, policy: CapturePolicy()) {
                _ = try? await imageRepo.insert(clip, limits: limits)
            }
            imageTimes.append(ms(clock.now - s))
        }
        report["imageProcessAndInsertMedianMs"] = percentile(imageTimes, 0.5)
        report["imageProcessAndInsertP95Ms"] = percentile(imageTimes, 0.95)
        let imageSummaries = (try? await imageRepo.open())?.summaries ?? []
        start = clock.now
        for summary in imageSummaries { _ = try? await imageRepo.thumbnail(for: summary.id) }
        report["thumbnailDecrypt40Ms"] = ms(clock.now - start)
        if let usage = try? await imageRepo.usage() { report["imageDatabaseBytes"] = usage.fileBytes }
        report["footprintAfterImagesMB"] = footprintMB()
        await imageRepo.close()

        // History full: every image insert must evict to fit a small budget (eviction + compaction cost).
        let fullRepo = HistoryRepository(directory: root.appending(path: "full"), keyStore: InMemoryKeyStore())
        _ = try? await fullRepo.open()
        let tight = StorageLimits(maxUnpinnedCount: 1000, retention: nil, budgetBytes: 3_000_000, payloadCapBytes: 20_000_000)
        var fullTimes: [Double] = []
        for i in 0..<60 {
            let png = syntheticPNG(width: 2560, height: 1600, seed: 100 + i)
            let snapshot = RawSnapshot(items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.png, data: png)])], changeCount: i, capturedAt: Date(), source: .unknown)
            guard case .accepted(let clip) = ClipProcessor.process(snapshot, policy: CapturePolicy()) else { continue }
            let s = clock.now
            _ = try? await fullRepo.insert(clip, limits: tight)
            if i >= 20 { fullTimes.append(ms(clock.now - s)) } // after the budget is full
        }
        report["insertAtCapacityMedianMs"] = percentile(fullTimes, 0.5)
        report["insertAtCapacityP95Ms"] = percentile(fullTimes, 0.95)
        if let usage = try? await fullRepo.usage() { report["atCapacityDatabaseBytes"] = usage.fileBytes }
        await fullRepo.close()

        // A 24 MP uncompressed TIFF (as Preview or some apps put on the clipboard).
        let tiff = syntheticImage(width: 6000, height: 4000, seed: 7, type: .tiff)
        report["tiffInputMB"] = Double(tiff.count) / 1_048_576
        start = clock.now
        let tiffOutcome = ClipProcessor.process(RawSnapshot(items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.tiff, data: tiff)])],
                                                            changeCount: 0, capturedAt: Date(), source: .unknown), policy: CapturePolicy())
        report["tiff24MPProcessMs"] = ms(clock.now - start)
        if case .accepted(let clip) = tiffOutcome { report["tiff24MPStoredPNGMB"] = Double(clip.payload.byteCount) / 1_048_576 }

        return (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    nonisolated private static func machine() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let mem = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        return "\(String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)), \(mem) GB"
    }

    nonisolated private static func syntheticPNG(width: Int, height: Int, seed: Int) -> Data {
        syntheticImage(width: width, height: height, seed: seed, type: .png)
    }

    nonisolated private static func syntheticImage(width: Int, height: Int, seed: Int, type: UTType) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var rng = UInt64(seed + 1) &* 6364136223846793005
        for _ in 0..<220 {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let x = CGFloat(rng % UInt64(width)), y = CGFloat((rng >> 20) % UInt64(height))
            let w = CGFloat(40 + (rng >> 8) % 400), h = CGFloat(10 + (rng >> 16) % 60)
            ctx.setFillColor(CGColor(red: CGFloat(rng % 255) / 255, green: CGFloat((rng >> 8) % 255) / 255, blue: CGFloat((rng >> 16) % 255) / 255, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
