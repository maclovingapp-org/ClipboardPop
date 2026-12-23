import AppKit
import SwiftUI

/// The floating history panel. It becomes key (so search accepts typing) without activating
/// ClipboardPop, which leaves the user's app frontmost for a later paste.
final class HistoryPanel: NSPanel {
    /// Returns true when the event was handled by the panel's keyboard model.
    var keyHandler: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: DS.Size.panelWidth, height: DS.Size.panelHeight),
            // Titled (with the title bar hidden) rather than borderless: only then does the window
            // server give the window a rounded outline, so its shadow and edge follow the glass.
            // A borderless window is a rectangle to the window server, and its shadow and edge
            // showed as a hard grey square past the glass's rounded corners.
            styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isMovable = false
        isFloatingPanel = true
        level = .floating
        // Join whichever Space (including full-screen apps) is active, without moving the user.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
        becomesKeyOnlyIfNeeded = false
        title = "ClipboardPop"
        setAccessibilityLabel("ClipboardPop history")
        // A titled non-activating panel would otherwise be announced as a system dialog.
        setAccessibilitySubrole(.systemFloatingWindow)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func cancelOperation(_ sender: Any?) {
        if keyHandler.map({ $0(NSEvent.escapeEvent(in: self)) }) != true { orderOut(nil) }
    }

}

private extension NSEvent {
    static func escapeEvent(in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }
}

/// Puts the SwiftUI panel content in the macOS 26 Liquid Glass material, or an opaque surface
/// when the user has Reduce Transparency on.
///
/// The surface view is installed *as the window's content view*, never inside a wrapper: the
/// window server takes a borderless window's outline (and so its shadow) from a glass or
/// vibrancy content view's own shape. Wrapped in a plain view, the outline was the full
/// rectangle and a hard grey square of shadow showed past the rounded corners.
@MainActor
final class PanelSurface: NSObject {
    private let hosting: NSView
    private weak var window: NSWindow?
    private var builtState: (Bool, Bool)?

    init(content: NSView, window: NSWindow) {
        hosting = content
        self.window = window
        super.init()
        rebuild()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    /// Rebuilds only when the transparency/contrast choice actually changed.
    @objc private func accessibilityChanged() {
        let state = (AccessibilityOverrides.reduceTransparency, AccessibilityOverrides.increaseContrast)
        if let built = builtState, built == state { return }
        rebuild()
    }

    private func rebuild() {
        guard let window else { return }
        builtState = (AccessibilityOverrides.reduceTransparency, AccessibilityOverrides.increaseContrast)
        hosting.removeFromSuperview()
        if AccessibilityOverrides.reduceTransparency {
            let view = OpaquePanelView(cornerRadius: DS.Radius.panel, outlined: AccessibilityOverrides.increaseContrast)
            view.addSubview(hosting)
            hosting.frame = view.bounds
            hosting.autoresizingMask = [.width, .height]
            window.contentView = view
        } else {
            let view = NSGlassEffectView()
            view.style = .regular
            view.cornerRadius = DS.Radius.panel
            view.contentView = hosting
            window.contentView = view
        }
        window.invalidateShadow()
    }
}

/// Reduce Transparency surface. A vibrancy view whose mask image is the rounded panel shape:
/// as a window's content view, that mask also defines the window's outline and shadow.
private final class OpaquePanelView: NSVisualEffectView {
    private let outline = CAShapeLayer()
    private let cornerRadius: CGFloat
    private let outlined: Bool

    init(cornerRadius: CGFloat, outlined: Bool) {
        self.cornerRadius = cornerRadius
        self.outlined = outlined
        super.init(frame: .zero)
        material = .windowBackground
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.mask(radius: cornerRadius)
        wantsLayer = true
        if outlined {
            outline.fillColor = nil
            outline.lineWidth = 1
            layer?.addSublayer(outline)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// A stretchable rounded-rect mask (cap insets keep the corners exact at any size).
    private static func mask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    override func layout() {
        super.layout()
        guard outlined else { return }
        // Inset by half the line width so the 1 pt outline sits fully inside the rounded shape.
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        outline.frame = bounds
        outline.path = CGPath(roundedRect: rect, cornerWidth: cornerRadius - 0.5, cornerHeight: cornerRadius - 0.5, transform: nil)
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            outline.strokeColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Positions, shows and dismisses the panel. Focus rules:
/// • the search field is first responder whenever the panel opens;
/// • ↑/↓, ↩, ⎋, ⌘1–9 and the other panel shortcuts are handled by the panel, everything else types;
/// • while an input method is composing text, every key goes to the input method.
final class HistoryPanelController: NSObject, NSWindowDelegate {
    enum Origin {
        case shortcut
        case statusItem(NSRect)
    }

    private let panel = HistoryPanel()
    private var surface: PanelSurface!
    private let model: AppModel
    let viewModel: PanelViewModel
    private var openedAt: ContinuousClock.Instant?
    private(set) var lastFrame: NSRect?

    var isVisible: Bool { panel.isVisible }

    init(model: AppModel) {
        self.model = model
        viewModel = PanelViewModel(model: model)
        super.init()
        let root = HistoryPanelView(model: model, viewModel: viewModel)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        // The panel's title bar is hidden; don't reserve space for it.
        hosting.safeAreaRegions = []
        surface = PanelSurface(content: hosting, window: panel)
        panel.delegate = self
        panel.keyHandler = { [weak self] event in self?.viewModel.handleKey(event) ?? false }
        panel.onResignKey = { [weak self] in self?.handleResignKey() }
        viewModel.requestClose = { [weak self] in self?.close() }
    }

    func toggle(from origin: Origin, startedAt: ContinuousClock.Instant = .now) {
        if panel.isVisible {
            close()
        } else {
            show(from: origin, startedAt: startedAt)
        }
    }

    func show(from origin: Origin, startedAt: ContinuousClock.Instant = .now) {
        // Record the paste target before any ClipboardPop window is shown.
        model.directPaste.recordTarget()
        model.permissions.refresh()
        model.history.dropExpiredLocally()
        viewModel.prepareForOpen()
        Task { await model.history.pruneIfExpired() }

        let frame = Self.frame(for: origin)
        panel.setFrame(frame, display: false)
        lastFrame = frame
        openedAt = startedAt
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        viewModel.focusSearch()
        DispatchQueue.main.async { [weak self] in
            guard let self, let openedAt = self.openedAt else { return }
            let elapsed = ContinuousClock.now - openedAt
            let ms = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
            Log.panel.info("Panel shown in \(ms, format: .fixed(precision: 1), privacy: .public) ms")
        }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        viewModel.didClose()
        model.thumbnails.releaseAll() // heavy previews are dropped while the panel is closed
    }

    private func handleResignKey() {
        // Clicking anywhere else dismisses the panel.
        guard panel.isVisible else { return }
        #if DEBUG
        // Visual review only: keep the panel up while screenshot tools take focus.
        if CommandLine.arguments.contains("--keep-panel-open") { return }
        #endif
        close()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard panel.isVisible, let screen = panel.screen else { return }
        let constrained = Self.constrain(panel.frame, to: screen.visibleFrame)
        if constrained != panel.frame { panel.setFrame(constrained, display: true) }
    }

    // MARK: Geometry

    static func frame(for origin: Origin) -> NSRect {
        switch origin {
        case .shortcut:
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
            let visible = screen.visibleFrame
            let size = panelSize(in: visible)
            // Horizontally centred; the top sits a little below the menu bar's visual weight.
            let x = visible.midX - size.width / 2
            let y = visible.maxY - size.height - max(24, (visible.height - size.height) * 0.18)
            return constrain(NSRect(origin: CGPoint(x: x, y: y), size: size), to: visible)
        case .statusItem(let buttonFrame):
            let screen = NSScreen.screens.first { $0.frame.intersects(buttonFrame) } ?? NSScreen.main ?? NSScreen.screens[0]
            let visible = screen.visibleFrame
            let size = panelSize(in: visible)
            let x = buttonFrame.midX - size.width / 2
            let y = min(buttonFrame.minY, visible.maxY) - size.height - 6
            return constrain(NSRect(origin: CGPoint(x: x, y: y), size: size), to: visible)
        }
    }

    static func panelSize(in visible: NSRect) -> CGSize {
        let width = min(DS.Size.panelWidth, visible.width - 16)
        let height = max(min(DS.Size.panelHeight, visible.height - 32), min(DS.Size.panelMinHeight, visible.height - 8))
        return CGSize(width: width, height: height)
    }

    static func constrain(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var f = frame
        f.size.width = min(f.width, visible.width - 8)
        f.size.height = min(f.height, visible.height - 8)
        f.origin.x = min(max(f.minX, visible.minX + 4), visible.maxX - f.width - 4)
        f.origin.y = min(max(f.minY, visible.minY + 4), visible.maxY - f.height - 4)
        return f
    }
}

/// System accessibility display options, with Debug-only launch flags that simulate them
/// (`--simulate-reduce-transparency`, `--simulate-increase-contrast`) for visual verification
/// without changing the Mac's settings.
enum AccessibilityOverrides {
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || simulated("--simulate-reduce-transparency")
    }

    static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast || simulated("--simulate-increase-contrast")
    }

    private static func simulated(_ flag: String) -> Bool {
        #if DEBUG
        CommandLine.arguments.contains(flag)
        #else
        false
        #endif
    }
}

