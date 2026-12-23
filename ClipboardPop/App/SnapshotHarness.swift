#if DEBUG
import AppKit
import ClipboardPopCore
import SwiftUI
import UniformTypeIdentifiers

/// Development-only visual review: `ClipboardPop --ephemeral --snapshots <dir>` seeds an
/// ephemeral history with synthetic fixtures and renders the main surfaces in light and dark
/// appearance to PNG files. It never touches real history, the Keychain or the user's clipboard.
@MainActor
enum SnapshotHarness {
    static func run(model: AppModel, outputDirectory: URL) async {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        model.settings.hasCompletedOnboarding = true
        await model.history.load()
        let vm = model.panel.viewModel

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            model.settings.captureConsentGiven = false
            model.stateChanged()
            vm.prepareForOpen()
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-consent-\(suffix)", into: outputDirectory)
            model.settings.captureConsentGiven = true
            model.stateChanged()
            vm.prepareForOpen()
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-empty-\(suffix)", into: outputDirectory)
        }

        await seed(model)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            vm.prepareForOpen()
            vm.moveSelection(1)
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-list-\(suffix)", into: outputDirectory)
            vm.query = "বাংলা"
            try? await Task.sleep(for: .milliseconds(150))
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-search-\(suffix)", into: outputDirectory)
            vm.query = ""
            vm.filter = .images
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-images-\(suffix)", into: outputDirectory)
            vm.filter = .all
            vm.prepareForOpen()
            vm.moveSelection(2)
            vm.togglePreview()
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-preview-\(suffix)", into: outputDirectory)
            vm.previewID = nil
            vm.confirmingClear = true
            model.capture.pause(for: 15 * 60)
            await render(HistoryPanelView(model: model, viewModel: vm), size: CGSize(width: 424, height: 560), glass: true, dark: dark, name: "panel-paused-confirm-\(suffix)", into: outputDirectory)
            vm.confirmingClear = false
            model.capture.resume()

            for page in OnboardingPage.allCases {
                model.windows.onboardingState.page = page
                await render(OnboardingView(model: model, state: model.windows.onboardingState), size: CGSize(width: 620, height: 600), glass: false, dark: dark, name: "onboarding-\(page.rawValue)-\(suffix)", into: outputDirectory)
            }
            let heights: [SettingsTab: CGFloat] = [.general: 520, .shortcuts: 600, .history: 620, .privacy: 640, .permissions: 680, .help: 620]
            for tab in SettingsTab.allCases {
                await render(SettingsRoot(tab: tab, model: model), size: CGSize(width: 580, height: heights[tab] ?? 600), glass: false, dark: dark, name: "settings-\(tab.title.lowercased())-\(suffix)", into: outputDirectory)
            }
        }
    }

    private static func seed(_ model: AppModel) async {
        let now = Date()
        func text(_ s: String, rich: Bool = false, source: SourceAttribution = .unknown) -> RawSnapshot {
            var reps = [ClipRepresentation(type: PasteboardTypes.plainText, data: Data(s.utf8))]
            if rich { reps.append(ClipRepresentation(type: PasteboardTypes.rtf, data: Data("{\\rtf1\\ansi {\\b \(s)}}".utf8))) }
            return RawSnapshot(items: [ClipPasteboardItem(representations: reps)], changeCount: 0, capturedAt: now, source: source)
        }
        let safari = SourceAttribution(bundleID: "com.apple.Safari", name: "Safari", confidence: .frontmostStable)
        let notes = SourceAttribution(bundleID: "com.apple.Notes", name: "Notes", confidence: .explicit)
        let xcode = SourceAttribution(bundleID: "com.apple.dt.Xcode", name: "Xcode", confidence: .frontmostStable)
        let png = renderedImage()
        let snapshots: [RawSnapshot] = [
            RawSnapshot(items: ["/System/Applications/TextEdit.app", NSHomeDirectory() + "/Documents/Quarterly Report – Final.pdf", NSHomeDirectory() + "/Desktop/Team photo.heic"].map {
                ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.fileURL, data: Data(URL(filePath: $0).absoluteString.utf8))])
            }, changeCount: 0, capturedAt: now, source: .unknown),
            RawSnapshot(items: [ClipPasteboardItem(representations: [ClipRepresentation(type: PasteboardTypes.png, data: png)])], changeCount: 0, capturedAt: now, source: safari),
            text("Thanks for the update! Let's meet Thursday at 3 PM to review the launch checklist and the final copy for the onboarding screens.", source: notes),
            text("func makePanel() -> NSPanel {\n    let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: true)\n    panel.level = .floating\n    return panel\n}", source: xcode),
            text("https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.property?language=swift", source: safari),
            text("আমার সোনার বাংলা, আমি তোমায় ভালোবাসি। Mixed scripts — مرحبا — 你好 ✨👩🏽‍💻"),
            text("Formatted heading with bold text", rich: true, source: notes),
            text("OK"),
        ]
        for (i, snap) in snapshots.enumerated() {
            if case .accepted(let clip) = ClipProcessor.process(snap, policy: CapturePolicy(skipLikelySecrets: false)) {
                _ = await model.history.insert(clip)
                if i == 2 { await model.history.setPinned(model.history.items.first!.id, true) }
            }
        }
    }

    private static func renderedImage() -> Data {
        let size = CGSize(width: 1600, height: 1000)
        let image = NSImage(size: size, flipped: false) { rect in
            NSGradient(starting: NSColor.systemTeal, ending: NSColor.systemIndigo)!.draw(in: rect, angle: 35)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: 200, y: 200, width: 1200, height: 600), xRadius: 60, yRadius: 60).fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    private static func render(_ view: some View, size: CGSize, glass: Bool, dark: Bool, name: String, into dir: URL) async {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isOpaque = false
        window.backgroundColor = glass ? .clear : .windowBackgroundColor
        var surface: PanelSurface?
        if glass {
            surface = PanelSurface(content: hosting, window: window)
        } else {
            window.contentView = hosting
        }
        let content = window.contentView!
        content.frame = CGRect(origin: .zero, size: size)
        defer { withExtendedLifetime(surface) {} }
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(700))
        content.layoutSubtreeIfNeeded()
        content.display()

        let scale: CGFloat = 2
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale) + 80, pixelsHigh: Int(size.height * scale) + 80,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pixels.size = CGSize(width: size.width + 40, height: size.height + 40)
        let cached = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
        content.cacheDisplay(in: content.bounds, to: cached)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
        // A desktop-like backdrop so translucent surfaces can be judged.
        let backdrop = NSRect(origin: .zero, size: pixels.size)
        NSGradient(colors: dark ? [NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.22, alpha: 1), NSColor(calibratedRed: 0.24, green: 0.14, blue: 0.30, alpha: 1)]
                               : [NSColor(calibratedRed: 0.62, green: 0.76, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.95, green: 0.80, blue: 0.86, alpha: 1)])!
            .draw(in: backdrop, angle: 30)
        cached.draw(in: NSRect(x: 20, y: 20, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        try? pixels.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "\(name).png"))
        window.orderOut(nil)
    }
}
#endif
