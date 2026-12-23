import AppKit
import ClipboardPopCore
import MaclovingKit
import Observation

/// Composition root: owns every service and coordinates user-level actions.
@Observable
final class AppModel {
    let settings: SettingsStore
    let history: HistoryStore
    let permissions: PermissionCenter
    let session: SessionMonitor
    let loginItem: LoginItemService
    let capture: CaptureCoordinator
    let hotKey: HotKeyService
    @ObservationIgnored let directPaste: DirectPasteService
    @ObservationIgnored let thumbnails: ThumbnailCache
    @ObservationIgnored let toast = ToastPresenter()
    /// Sparkle updates from macloving.app (free app: no sign-in, no licence check). Not started in
    /// Debug builds or the `--ephemeral` test sandbox, so development and automated runs never check.
    @ObservationIgnored private(set) var macloving: Macloving?

    @ObservationIgnored private(set) var panel: HistoryPanelController!
    @ObservationIgnored private(set) var statusItem: StatusItemController!
    @ObservationIgnored private(set) var windows: WindowCoordinator!

    /// True when running in the `--ephemeral` test sandbox.
    @ObservationIgnored let isEphemeral: Bool

    /// Set when the global shortcut fires while onboarding is open (drives the tutorial).
    var shortcutPressCount = 0

    init() {
        var defaults = UserDefaults.standard
        var directory = AppInfo.dataDirectory
        var keyStore: any MasterKeyStore = KeychainMasterKeyStore(service: AppInfo.keychainService)
        var capturePasteboard = NSPasteboard.general
        // Testing/measurement only: `--ephemeral` uses a throwaway folder, an in-memory key and a
        // separate preferences domain, so rebuilt (re-signed) builds and benchmarks never trigger
        // Keychain prompts or touch real history. `--consent` pre-accepts saving inside that sandbox.
        let ephemeral = CommandLine.arguments.contains("--ephemeral")
        if ephemeral {
            let suite = "\(AppInfo.bundleID).ephemeral"
            directory = FileManager.default.temporaryDirectory.appending(path: "ClipboardPop-Ephemeral-\(ProcessInfo.processInfo.processIdentifier)")
            keyStore = InMemoryKeyStore()
            defaults = UserDefaults(suiteName: suite) ?? .standard
            if CommandLine.arguments.contains("--reset-preferences") { defaults.removePersistentDomain(forName: suite) }
            if CommandLine.arguments.contains("--consent") {
                defaults.set(true, forKey: SettingsStore.Key.consent.rawValue)
                defaults.set(true, forKey: SettingsStore.Key.onboarding.rawValue)
            }
            // `--pasteboard <name>` watches a private named pasteboard, so fixtures for visual review
            // never overwrite the real clipboard or reach another clipboard manager's history.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--pasteboard"), i + 1 < args.count {
                capturePasteboard = NSPasteboard(name: NSPasteboard.Name(args[i + 1]))
            }
        }
        isEphemeral = ephemeral
        let settings = SettingsStore(defaults: defaults)
        let repository = HistoryRepository(directory: directory, keyStore: keyStore)
        let history = HistoryStore(repository: repository, settings: settings)
        let permissions = PermissionCenter(settings: settings)
        let session = SessionMonitor()
        self.settings = settings
        self.history = history
        self.permissions = permissions
        self.session = session
        loginItem = LoginItemService()
        capture = CaptureCoordinator(settings: settings, history: history, permissions: permissions, session: session, pasteboard: capturePasteboard)
        hotKey = HotKeyService()
        directPaste = DirectPasteService()
        thumbnails = ThumbnailCache(history: history)
    }

    // MARK: Startup

    func start() {
        settings.applyAppearance()
        windows = WindowCoordinator(model: self)
        panel = HistoryPanelController(model: self)
        statusItem = StatusItemController(model: self)

        session.onChange = { [weak self] in self?.stateChanged() }
        permissions.onChange = { [weak self] in self?.stateChanged() }
        session.start()
        permissions.start()
        loginItem.refresh()
        applyLoginItemDefault()
        capture.start()
        #if !DEBUG
        if !isEphemeral { macloving = Macloving(appSlug: "clipboardpop") }
        #endif

        hotKey.onPress = { [weak self] in self?.shortcutPressed() }
        if isEphemeral {
            // Test sandbox only: lets automated checks open the panel exactly as the shortcut does.
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.togglePanel"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shortcutPressed() }
            }
            // Test sandbox only: open the panel as the shortcut would (recording the frontmost app as
            // the paste target), then use the first item with Paste — the same path as pressing Return.
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.pasteFirst"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.panel.show(from: .shortcut)
                    guard let id = self.panel.viewModel.results.first?.id else { return }
                    Task { await self.perform(.paste, on: id) }
                }
            }
            // Test sandbox only: open secondary windows for visual review.
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.showAbout"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windows.showAbout() }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.showOnboarding"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windows.showOnboarding() }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.showToast"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.toast.show("Copied — press ⌘V to paste", near: nil) }
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("\(AppInfo.bundleID).test.showSettings"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windows.showSettings() }
            }
        }
        hotKey.register(settings.shortcut)

        observeStatus()
        startHousekeeping()
        Task {
            await history.load()
            stateChanged()
        }

        if !settings.hasCompletedOnboarding {
            windows.showOnboarding()
        }
    }

    /// ClipboardPop opens at login by default. This is applied once; turning it off in Settings is
    /// remembered. Skipped for the test sandbox and for Debug builds (a separate dev identity).
    private func applyLoginItemDefault() {
        #if DEBUG
        return
        #else
        guard !isEphemeral, !settings.loginItemDefaultApplied else { return }
        settings.loginItemDefaultApplied = true
        if loginItem.status == .disabled { loginItem.setEnabled(true) }
        #endif
    }

    /// Re-evaluates capture and refreshes the menu-bar icon whenever a relevant input changes.
    func stateChanged() {
        capture.reconcile()
        statusItem?.refreshIcon()
        retryHistoryIfKeychainRecovered()
    }

    @ObservationIgnored private var retryingHistory = false

    /// After unlock, wake or activation, retry opening history if the Keychain was only temporarily
    /// unavailable. Never retries after an explicit denial (that would just show the prompt again).
    private func retryHistoryIfKeychainRecovered() {
        guard history.isWaitingForKeychain, !session.isSuspended, !retryingHistory else { return }
        retryingHistory = true
        Task {
            await history.load()
            retryingHistory = false
            capture.reconcile()
            statusItem?.refreshIcon()
        }
    }

    @ObservationIgnored private var pruneTimer: Timer?
    @ObservationIgnored private var activeToken: (any NSObjectProtocol)?

    /// Age limits are enforced on insert, on panel open and hourly (with generous tolerance).
    private func startHousekeeping() {
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.history.prune() }
            }
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        pruneTimer = timer
        activeToken = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryHistoryIfKeychainRecovered() }
        }
    }

    private func observeStatus() {
        withObservationTracking {
            _ = capture.status
            _ = history.state
            _ = settings.pauseState
            _ = settings.captureConsentGiven
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.capture.reconcile()
                self.statusItem.refreshIcon()
                self.observeStatus()
            }
        }
    }

    func reloadHistory() async {
        await history.load()
        stateChanged()
    }

    // MARK: Panel

    private func shortcutPressed() {
        let started = ContinuousClock.now
        if windows.onboardingState.isTutorialActive {
            shortcutPressCount += 1
        }
        panel.toggle(from: .shortcut, startedAt: started)
    }

    func showPanel(from origin: HistoryPanelController.Origin) {
        panel.show(from: origin)
    }

    func closePanel() {
        panel?.close()
    }

    // MARK: Item actions

    enum ItemAction {
        case copy, paste, copyPlainText, pastePlainText, copyPaths

        var wantsPaste: Bool { self == .paste || self == .pastePlainText }
    }

    @ObservationIgnored private var actionInFlight = false

    /// Runs one item action at a time. The panel closes before anything is awaited, so repeated or
    /// overlapping keystrokes can't start a second write or paste.
    func perform(_ action: ItemAction, on id: UUID) async {
        guard !actionInFlight, let summary = history.items.first(where: { $0.id == id }) else { return }
        actionInFlight = true
        defer { actionInFlight = false }
        let frame = panel.lastFrame
        closePanel()
        guard let payload = await history.payload(for: id) else {
            toast.show("This item couldn't be read.", symbol: "exclamationmark.triangle.fill", near: frame)
            return
        }
        let variant: PasteboardWriter.Variant = switch action {
        case .copy, .paste: .original
        case .copyPlainText, .pastePlainText: summary.kind == .files ? .filePaths : .plainText
        case .copyPaths: .filePaths
        }
        guard let result = PasteboardWriter.write(payload, variant: variant, to: .general) else {
            toast.show("Nothing to copy from this item.", symbol: "exclamationmark.triangle.fill", near: frame)
            return
        }
        capture.noteSelfWrite(changeCount: result.changeCount)
        guard result.succeeded else {
            toast.show("macOS didn't accept the clipboard write. Try again.", symbol: "exclamationmark.triangle.fill", near: frame)
            return
        }
        await history.markUsed(id)

        guard action.wantsPaste else {
            toast.show(variant == .original ? "Copied" : (variant == .filePaths ? "Copied path" : "Copied as plain text"), near: frame)
            return
        }
        permissions.refresh()
        let conditions = directPaste.conditions(requested: true, permissionGranted: permissions.directPasteAvailable)
        switch DirectPastePlanner.decide(conditions) {
        case .paste:
            switch await directPaste.sendPaste() {
            case .sent(let name):
                toast.show("Paste sent to \(name)", near: frame)
            case .fallback(let reason):
                toast.show(reason.message, symbol: "exclamationmark.circle.fill", near: frame)
            }
        case .copyOnly(let reason):
            toast.show(reason.message, symbol: "exclamationmark.circle.fill", near: frame)
        }
    }

    // MARK: Confirmed actions (menu bar / Settings)

    func confirmClearUnpinned() {
        let count = history.unpinnedCount
        guard count > 0 else { return }
        closePanel()
        let alert = NSAlert()
        alert.messageText = "Clear \(count) unpinned item\(count == 1 ? "" : "s")?"
        alert.informativeText = "Pinned items are kept. This doesn't change what's on your clipboard right now."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        Self.makeSafeDefault(alert)
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            Log.storage.notice("Clear unpinned confirmed by user")
            Task { await history.clearUnpinned() }
        }
    }

    func confirmDeleteAll() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete all history, including pinned items?"
        alert.informativeText = "All \(history.items.count) items will be permanently removed from this Mac. This can't be undone. Your current clipboard is not changed."
        alert.addButton(withTitle: "Delete All")
        alert.addButton(withTitle: "Cancel")
        Self.makeSafeDefault(alert)
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            Log.storage.notice("Delete all confirmed by user")
            Task { await history.deleteAll() }
        }
    }

    func confirmResetHistory() {
        closePanel()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Reset ClipboardPop history?"
        alert.informativeText = "This permanently deletes the encrypted history file and its key from your keychain, then starts a new, empty history. Items that can't currently be read will be lost."
        alert.addButton(withTitle: "Reset History")
        alert.addButton(withTitle: "Cancel")
        Self.makeSafeDefault(alert)
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            Log.storage.notice("Reset history confirmed by user")
            Task {
                await history.resetEverything()
                stateChanged()
            }
        }
    }

    /// For destructive confirmations, Return and Escape both choose Cancel; the destructive button
    /// has to be clicked deliberately.
    static func makeSafeDefault(_ alert: NSAlert) {
        guard alert.buttons.count >= 2 else { return }
        let destructive = alert.buttons[0], cancel = alert.buttons[1]
        destructive.hasDestructiveAction = true
        destructive.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.initialFirstResponder = cancel
    }

    /// Clears the system clipboard itself (separate from history).
    func clearCurrentClipboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        capture.noteSelfWrite(changeCount: pb.changeCount)
        toast.show("Clipboard cleared", near: nil)
    }

    // MARK: Consent & onboarding

    func giveCaptureConsent() {
        settings.captureConsentGiven = true
        stateChanged()
    }

    func turnOffHistoryCapture() {
        settings.captureConsentGiven = false
        stateChanged()
    }

    func onboardingClosed() {
        settings.hasCompletedOnboarding = true
        windows.onboardingState.isTutorialActive = false
    }

    // MARK: Shortcut

    @discardableResult
    func applyShortcut(_ shortcut: KeyShortcut?) -> HotKeyService.RegistrationState {
        let result = hotKey.register(shortcut)
        switch result {
        case .registered, .off:
            settings.shortcut = shortcut
        default:
            break // keep the previous, working shortcut in settings
        }
        return result
    }

    // MARK: Shutdown

    /// Work to run at quit, independent of the main actor.
    func shutdownWork() -> @Sendable () async -> Void {
        let repository = history.repositoryForShutdown
        let clear = settings.clearUnpinnedOnQuit && history.state.isReady
        let ephemeral = isEphemeral
        return {
            if clear {
                let removed = (try? await repository.clearUnpinned())?.count ?? 0
                Log.storage.notice("Cleared \(removed, privacy: .public) unpinned items on quit (setting is on)")
            }
            await repository.close()
            if ephemeral { try? FileManager.default.removeItem(at: repository.directory) } // test sandbox only
        }
    }
}
