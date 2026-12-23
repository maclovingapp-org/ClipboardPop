import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import ClipboardPopCore

/// A throwaway directory under the system temp folder. Tests never touch live app storage.
struct TempDirectory {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appending(path: "ClipboardPopTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

enum Fixtures {
    static func textClip(_ text: String, at date: Date = Date(), source: SourceAttribution = .unknown) -> ProcessedClip {
        let snapshot = RawSnapshot(
            items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.plainText, data: Data(text.utf8))])],
            changeCount: 1,
            capturedAt: date,
            source: source
        )
        guard case .accepted(let clip) = ClipProcessor.process(snapshot, policy: CapturePolicy(skipLikelySecrets: false)) else {
            fatalError("fixture rejected")
        }
        return clip
    }

    static func imageClip(width: Int = 64, height: Int = 48) -> ProcessedClip {
        let snapshot = RawSnapshot(
            items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.png, data: png(width: width, height: height))])],
            changeCount: 1,
            capturedAt: Date(),
            source: .unknown
        )
        guard case .accepted(let clip) = ClipProcessor.process(snapshot, policy: CapturePolicy()) else { fatalError("fixture rejected") }
        return clip
    }

    static func png(width: Int, height: Int, alpha: Bool = false) -> Data {
        image(width: width, height: height, alpha: alpha, type: .png)
    }

    static func image(width: Int, height: Int, alpha: Bool, type: UTType) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    /// A tiny, valid PNG whose header claims enormous dimensions (a decompression bomb shape).
    static func bombPNG(width: UInt32, height: UInt32) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func chunk(_ type: String, _ body: Data) {
            var length = UInt32(body.count).bigEndian
            data.append(Data(bytes: &length, count: 4))
            let typed = Data(type.utf8) + body
            data.append(typed)
            var crc = crc32(typed).bigEndian
            data.append(Data(bytes: &crc, count: 4))
        }
        var ihdr = Data()
        var w = width.bigEndian, h = height.bigEndian
        ihdr.append(Data(bytes: &w, count: 4))
        ihdr.append(Data(bytes: &h, count: 4))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0]) // 8-bit RGB
        chunk("IHDR", ihdr)
        chunk("IDAT", Data([0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]))
        chunk("IEND", Data())
        return data
    }

    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
            table[i] = c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }

    static let generous = StorageLimits(maxUnpinnedCount: 1000, retention: nil, budgetBytes: 500_000_000, payloadCapBytes: 20_000_000)
}

/// Reads every byte of the database and its WAL/SHM files.
func rawDatabaseBytes(in directory: URL) -> Data {
    var all = Data()
    for name in ["History.sqlite", "History.sqlite-wal", "History.sqlite-shm"] {
        if let data = try? Data(contentsOf: directory.appending(path: name)) { all.append(data) }
    }
    return all
}
