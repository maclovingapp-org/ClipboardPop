import AppKit
import ApplicationServices
import Observation

/// Reports the real state of the two system controls ClipboardPop depends on, and links to the
/// right System Settings panes. It never changes a privacy setting itself.
@Observable
final class PermissionCenter {
    /// From `NSPasteboard.accessBehavior` (macOS 15.4+): the user's per-app "Paste from Other Apps" choice.
    enum ClipboardAccess: Equatable {
        /// Never asked yet; the system shows its alert on first background read.
        case notDetermined
        /// The system asks before each background read, so automatic history would prompt repeatedly.
        case asksEachTime
        case allowed
        case denied

        /// Whether ClipboardPop may read the clipboard automatically without causing a prompt loop.
        var permitsAutomaticReading: Bool { self == .allowed || self == .notDetermined }
    }

    enum Accessibility: Equatable {
        case granted
        /// Never granted on this build.
        case notGranted
        /// Was granted before (or the user just enabled it) but macOS does not trust this build now — typical after an update.
        case revoked
        /// Accessibility trust is reported, but event posting is not yet available until relaunch.
        case needsRelaunch
        /// Running from a temporary, randomized location (App Translocation) where grants do not stick.
        case unavailableTranslocated
    }

    private(set) var clipboardAccess: ClipboardAccess = .notDetermined
    private(set) var accessibility: Accessibility = .notGranted
    var onChange: (() -> Void)?

    @ObservationIgnored private var settings: SettingsStore
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var activationToken: (any NSObjectProtocol)?

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func start() {
        refresh()
        activationToken = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        let newClipboard = Self.readClipboardAccess()
        let newAX = readAccessibility()
        if newAX == .granted { settings.directPasteWasGranted = true }
        let changed = newClipboard != clipboardAccess || newAX != accessibility
        clipboardAccess = newClipboard
        accessibility = newAX
        if changed { onChange?() }
    }

    /// Cheap check used on every clipboard change.
    func refreshClipboardAccess() {
        let access = Self.readClipboardAccess()
        guard access != clipboardAccess else { return }
        clipboardAccess = access
        onChange?()
    }

    static func readClipboardAccess() -> ClipboardAccess {
        switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow: .allowed
        case .alwaysDeny: .denied
        case .ask: .asksEachTime
        case .default: .notDetermined
        @unknown default: .notDetermined
        }
    }

    private func readAccessibility() -> Accessibility {
        if AppInfo.isTranslocated { return .unavailableTranslocated }
        let trusted = AXIsProcessTrusted()
        let canPost = CGPreflightPostEventAccess()
        if trusted && canPost { return .granted }
        if trusted && !canPost { return .needsRelaunch }
        if canPost { return .granted }
        return settings.directPasteWasGranted ? .revoked : .notGranted
    }

    var directPasteAvailable: Bool { accessibility == .granted }

    // MARK: Requests and System Settings

    /// Shows macOS's own Accessibility prompt. Only called after the user chooses Direct Paste.
    func requestAccessibility() {
        // Value of kAXTrustedCheckOptionPrompt (a C global that strict concurrency rejects).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        pollBriefly()
    }

    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let pasteboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
        pollBriefly()
    }

    func openPasteboardSettings() {
        NSWorkspace.shared.open(Self.pasteboardSettingsURL)
        pollBriefly()
    }

    /// After sending the user to System Settings, check every 2 s for up to 2 minutes, then stop.
    private func pollBriefly() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.refresh()
                if self.accessibility == .granted && self.clipboardAccess == .allowed { return }
            }
        }
    }

    /// Relaunches the app (used when macOS needs a fresh process to honour a new grant).
    func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let url = Bundle.main.bundleURL
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            // Only quit once the new instance is actually running.
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}
