import Foundation
import Testing
import UniformTypeIdentifiers
@testable import ClipboardPopCore

@Suite("Clip processing")
struct ProcessorTests {
    private func snapshot(_ reps: [[(String, Data)]]) -> RawSnapshot {
        RawSnapshot(
            items: reps.map { ClipPasteboardItem(representations: $0.map { ClipRepresentation(type: $0.0, data: $0.1) }) },
            changeCount: 7, capturedAt: Date(), source: .unknown)
    }

    private func accepted(_ outcome: ProcessingOutcome) -> ProcessedClip? {
        if case .accepted(let clip) = outcome { return clip }
        return nil
    }

    @Test func plainTextKeepsExactBytes() throws {
        let text = "  Line one\n\tবাংলা লেখা ✨ 👩🏽‍💻\r\nمرحبا — mixed scripts  \n"
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data(text.utf8))]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .text)
        #expect(clip.payload.plainText == text)
        #expect(clip.metadata.previewText.hasPrefix("  Line one\n    বাংলা লেখা ✨ 👩🏽‍💻"))
        #expect(clip.metadata.characterCount == text.count)
    }

    @Test func singleURLBecomesLink() throws {
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("https://www.example.com/a/very/long/path?q=1".utf8))]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .link)
        #expect(clip.metadata.title == "example.com")
        #expect(clip.metadata.linkURL == "https://www.example.com/a/very/long/path?q=1")
    }

    @Test func proseWithURLStaysText() throws {
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("see https://example.com".utf8))]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .text)
    }

    @Test func richTextKeepsAllRepresentations() throws {
        let rtf = Data(#"{\rtf1\ansi {\b Bold} text}"#.utf8)
        let html = Data("<b>Bold</b> text<script>alert(1)</script>".utf8)
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("Bold text".utf8)), (PasteboardTypes.rtf, rtf), (PasteboardTypes.html, html)]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .richText)
        #expect(clip.payload.items[0].types == [PasteboardTypes.plainText, PasteboardTypes.rtf, PasteboardTypes.html])
        #expect(clip.payload.items[0].data(for: PasteboardTypes.rtf) == rtf)
    }

    @Test func htmlOnlyIsPreviewedInertly() throws {
        let html = Data("<html><head><title>T</title></head><body><p>Hello&nbsp;<b>world</b></p><script>steal()</script><img src=\"https://tracker.example/x.png\"></body></html>".utf8)
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.html, html)]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .richText)
        #expect(clip.metadata.previewText == "Hello world")
        #expect(!clip.metadata.searchText.contains("steal"))
    }

    @Test func codeIsDetected() throws {
        let code = "func greet() {\n    print(\"hi\")\n}\n"
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data(code.utf8))]]), policy: CapturePolicy())))
        #expect(clip.metadata.isCodeLike)
        let prose = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("Meeting notes:\nBring the slides.".utf8))]]), policy: CapturePolicy())))
        #expect(!prose.metadata.isCodeLike)
    }

    @Test func multipleFilesStaySeparateItems() throws {
        let urls = ["file:///Users/test/Documents/Report%20Final.pdf", "file:///Users/test/Pictures/Photo.jpg", "file:///Users/test/Notes.txt"]
        let clip = try #require(accepted(ClipProcessor.process(snapshot(urls.map { [(PasteboardTypes.fileURL, Data($0.utf8)), (PasteboardTypes.tiff, Data([1, 2, 3]))] }), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .files)
        #expect(clip.payload.items.count == 3)
        #expect(clip.payload.items.allSatisfy { $0.types == [PasteboardTypes.fileURL] }) // Finder's icon image is dropped
        #expect(clip.metadata.fileNames == ["Report Final.pdf", "Photo.jpg", "Notes.txt"])
        #expect(clip.metadata.fileCount == 3)
    }

    @Test func imageGetsBoundedThumbnail() throws {
        let png = Fixtures.png(width: 1600, height: 900)
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.png, png)]]), policy: CapturePolicy())))
        #expect(clip.metadata.kind == .image)
        #expect(clip.metadata.imagePixelWidth == 1600)
        #expect(clip.metadata.imagePixelHeight == 900)
        let thumb = try #require(clip.thumbnail)
        let inspection = try ImageProcessing.inspect(thumb, maxPixels: .max, maxDimension: .max)
        #expect(max(inspection.pixelWidth, inspection.pixelHeight) <= ImageProcessing.thumbnailMaxPixelSize)
        #expect(clip.payload.items[0].data(for: PasteboardTypes.png) == png)
    }

    @Test func tiffIsStoredAsPNG() throws {
        let tiff = Fixtures.image(width: 300, height: 200, alpha: true, type: .tiff)
        let clip = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.tiff, tiff)]]), policy: CapturePolicy())))
        #expect(clip.payload.items[0].types == [PasteboardTypes.png])
        #expect(clip.metadata.imageTypeLabel == "TIFF")
        #expect(try ImageProcessing.inspect(clip.payload.items[0].representations[0].data, maxPixels: .max, maxDimension: .max).pixelWidth == 300)
    }

    @Test func decompressionBombIsRejectedBeforeDecoding() {
        // Tiny on disk, enormous when decoded. ImageIO may refuse the header itself; either way it is never decoded.
        let bomb = Fixtures.bombPNG(width: 60_000, height: 60_000)
        #expect(bomb.count < 200)
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.png, bomb)]]), policy: CapturePolicy())
        switch outcome {
        case .rejected(.imageTooLarge), .rejected(.processingFailed): break
        default: Issue.record("expected rejection, got \(outcome)")
        }
    }

    @Test func pixelLimitIsCheckedFromHeader() {
        let png = Fixtures.png(width: 400, height: 300)
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.png, png)]]), policy: CapturePolicy(maxImagePixels: 100_000))
        guard case .rejected(.imageTooLarge) = outcome else { Issue.record("got \(outcome)"); return }
        let tooWide = ClipProcessor.process(snapshot([[(PasteboardTypes.png, png)]]), policy: CapturePolicy(maxImageDimension: 399))
        guard case .rejected(.imageTooLarge) = tooWide else { Issue.record("got \(tooWide)"); return }
    }

    @Test func malformedImageIsRejectedQuietly() {
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.png, Data("not an image".utf8))]]), policy: CapturePolicy())
        guard case .rejected(.processingFailed) = outcome else { Issue.record("got \(outcome)"); return }
    }

    @Test func likelySecretsAreSkippedWhenEnabled() {
        let token = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data(token.utf8))]]), policy: CapturePolicy(skipLikelySecrets: true))
        guard case .rejected(.likelySecret) = outcome else { Issue.record("got \(outcome)"); return }
        let allowed = ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data(token.utf8))]]), policy: CapturePolicy(skipLikelySecrets: false))
        guard case .accepted = allowed else { Issue.record("expected accept"); return }
    }

    @Test func payloadCapIsEnforced() {
        let big = Data(repeating: 0x61, count: 2_000_000)
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, big)]]), policy: CapturePolicy(payloadCapBytes: 1_000_000))
        guard case .rejected(.tooLarge) = outcome else { Issue.record("got \(outcome)"); return }
    }

    @Test func whitespaceOnlyIsIgnored() {
        let outcome = ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("  \n\t ".utf8))]]), policy: CapturePolicy())
        guard case .rejected = outcome else { Issue.record("expected rejection"); return }
    }

    @Test func canonicalKeyIsDeterministic() throws {
        let a = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("same".utf8))]]), policy: CapturePolicy())))
        let b = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("same".utf8)), (PasteboardTypes.rtf, Data("{\\rtf1 same}".utf8))]]), policy: CapturePolicy())))
        #expect(a.canonicalKey == b.canonicalKey) // newest representation replaces the stored one
        let c = try #require(accepted(ClipProcessor.process(snapshot([[(PasteboardTypes.plainText, Data("different".utf8))]]), policy: CapturePolicy())))
        #expect(a.canonicalKey != c.canonicalKey)
    }
}

@Suite("Secret detector")
struct SecretDetectorTests {
    @Test(arguments: [
        "sk-proj-abc123DEF456ghi789JKL012mno345",
        "AKIAIOSFODNN7EXAMPLE",
        "xoxb-1234567890-abcdefABCDEF",
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
        "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ\n-----END OPENSSH PRIVATE KEY-----",
        "4111 1111 1111 1111",
    ])
    func flagsSecrets(_ text: String) {
        #expect(SecretDetector.detect(text) != nil)
    }

    @Test(arguments: [
        "Hello there, this is ordinary prose.",
        "https://example.com/path",
        "1234 5678 9012 3456",           // fails Luhn
        "sk-",                           // too short
        "skeleton-key-design-document",  // no digits
        "eyJ not a token",
        "Phone: 555 123 4567",
    ])
    func ignoresOrdinaryText(_ text: String) {
        #expect(SecretDetector.detect(text) == nil)
    }
}
