import AppKit
import ClipboardPopCore
import Observation

/// Watches the general pasteboard and feeds eligible snapshots into history.
///
/// `NSPasteboard` offers no change notifications, so the coordinator compares `changeCount`
/// on a 500 ms timer (with tolerance) while — and only while — capture is eligible. A change
/// count is an integer comparison; payload data is read only when it changes and every check
/// passes. Very rapid successive copies can replace each other between checks; history is best effort.
@Observable
final class CaptureCoordinator {
    enum Status: Equatable {
        case capturing
        case notConsented
        case paused(until: Date?)
        case clipboardAccessDenied
        case clipboardAccessAsks
        case storageLocked
        case suspended
    }

    private(set) var status: Status = .notConsented
    /// The most recent quiet skip, shown briefly in the panel footer.
    struct SkipEvent: Equatable {
        var reason: CaptureSkipReason
        var date: Date
    }

    /// Equatable, so clearing an already-clear value on every save doesn't notify observers.
    private(set) var lastSkip: SkipEvent?

    static let pollInterval: TimeInterval = 0.5

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let permissions: PermissionCenter
    @ObservationIgnored private let session: SessionMonitor
    @ObservationIgnored private let pasteboard: NSPasteboard

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var resumeTimer: Timer?
    @ObservationIgnored private var lastChangeCount = 0
    /// Change counts produced by ClipboardPop's own writes; each is consumed exactly once.
    @ObservationIgnored private var selfWrites: Set<Int> = []
    @ObservationIgnored private var activationToken: (any NSObjectProtocol)?
    @ObservationIgnored private var activatedSinceLastTick: Set<String> = []
    @ObservationIgnored private var frontmostChangedSinceLastTick = false
    /// The app that was frontmost at the previous tick: it may have made a copy just before the user switched away.
    @ObservationIgnored private var lastTickFrontmostBundleID: String?
    @ObservationIgnored private var pending: [RawSnapshot] = []
    @ObservationIgnored private var processing = false

    init(settings: SettingsStore, history: HistoryStore, permissions: PermissionCenter, session: SessionMonitor, pasteboard: NSPasteboard = .general) {
        self.settings = settings
        self.history = history
        self.permissions = permissions
        self.session = session
        self.pasteboard = pasteboard
    }

    func start() {
        activationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                self.frontmostChangedSinceLastTick = true
                if let bundleID { self.activatedSinceLastTick.insert(bundleID) }
            }
        }
        reconcile()
    }

    // MARK: Eligibility

    /// Re-evaluates whether capture should run and starts or stops the timer accordingly.
    func reconcile() {
        let now = Date()
        let normalized = settings.pauseState.normalized(at: now)
        if normalized != settings.pauseState { settings.pauseState = normalized }

        let newStatus: Status
        if !settings.captureConsentGiven {
            newStatus = .notConsented
        } else if settings.pauseState.isPaused(at: now) {
            if case .until(let date) = settings.pauseState { newStatus = .paused(until: date) } else { newStatus = .paused(until: nil) }
        } else if !history.state.isReady {
            newStatus = .storageLocked
        } else if permissions.clipboardAccess == .denied {
            newStatus = .clipboardAccessDenied
        } else if permissions.clipboardAccess == .asksEachTime {
            newStatus = .clipboardAccessAsks
        } else if session.isSuspended {
            newStatus = .suspended
        } else {
            newStatus = .capturing
        }
        status = newStatus
        scheduleAutoResume()

        if newStatus == .capturing {
            if timer == nil { startTimer() }
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        // Baseline: whatever is on the clipboard now (left over from before consent, from a pause,
        // or from while the Mac was asleep or locked) is deliberately not saved.
        lastChangeCount = pasteboard.changeCount
        activatedSinceLastTick = []
        frontmostChangedSinceLastTick = false
        lastTickFrontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.4 // let macOS coalesce wakeups; a copy is still seen within ~1 s
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Log.capture.info("Capture started")
    }

    private func stopTimer() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        Log.capture.info("Capture stopped: \(String(describing: self.status), privacy: .public)")
    }

    /// A single one-shot timer at a timed pause's expiry; no polling while paused.
    private func scheduleAutoResume() {
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard case .until(let date) = settings.pauseState, date > Date() else { return }
        let t = Timer(fire: date.addingTimeInterval(0.5), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        resumeTimer = t
    }

    // MARK: Pause

    func pause(for duration: TimeInterval?) {
        settings.pauseState = duration.map { .until(Date().addingTimeInterval($0)) } ?? .indefinitely
        reconcile()
    }

    func resume() {
        settings.pauseState = .running
        reconcile()
    }

    // MARK: Self writes

    /// Records a clipboard write made by ClipboardPop so it is not captured as a new item.
    func noteSelfWrite(changeCount: Int) {
        selfWrites.insert(changeCount)
        if selfWrites.count > 16 { selfWrites.remove(selfWrites.min()!) }
    }

    // MARK: Polling

    private func tick() {
        let count = pasteboard.changeCount
        let front = NSWorkspace.shared.frontmostApplication
        let frontID = front?.bundleIdentifier
        // Every app that may have been frontmost during this interval: the previous tick's app,
        // anything activated since, and the current one. All are checked against exclusions.
        var active = activatedSinceLastTick
        if let previous = lastTickFrontmostBundleID { active.insert(previous) }
        if let frontID { active.insert(frontID) }
        let frontmostChanged = frontmostChangedSinceLastTick
        activatedSinceLastTick = []
        frontmostChangedSinceLastTick = false
        lastTickFrontmostBundleID = frontID
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        if selfWrites.remove(count) != nil { return }

        // Re-check clipboard privacy before reading: reading under "ask" would prompt every time.
        // (Only the pasteboard setting; Accessibility isn't needed for capture.)
        permissions.refreshClipboardAccess()
        guard permissions.clipboardAccess.permitsAutomaticReading else {
            reconcile()
            return
        }

        // Copies made inside ClipboardPop's own windows (Settings fields etc.) aren't history.
        // Only when ClipboardPop was the sole frontmost app for the whole interval: a copy made in
        // another app just before clicking a ClipboardPop window is still saved.
        if active == [AppInfo.bundleID] { return }
        let context = CaptureContext(
            frontmostBundleID: frontID,
            frontmostName: front?.localizedName,
            frontmostWasStable: !frontmostChanged,
            bundleIDsActiveDuringInterval: active
        )

        switch PasteboardSnapshotReader.read(from: pasteboard, expectedChangeCount: count, policy: settings.capturePolicy, context: context) {
        case .snapshot(let snapshot):
            enqueue(snapshot)
        case .skipped(.inconsistent):
            // Another write raced with our read. Nothing is kept; the next tick sees the newer
            // change count and reads that instead, so retries are bounded by the poll rate.
            Log.capture.debug("Inconsistent snapshot discarded")
        case .skipped(let reason):
            noteSkip(reason)
        }
    }

    private func noteSkip(_ reason: CaptureSkipReason) {
        lastSkip = SkipEvent(reason: reason, date: Date())
        Log.capture.info("Capture skipped: \(String(describing: reason), privacy: .public)")
    }

    /// Backlog bounds: at most 4 snapshots and 64 MB waiting (older ones are dropped first).
    private static let backlogBytes = 64_000_000

    private func enqueue(_ snapshot: RawSnapshot) {
        pending.append(snapshot)
        while pending.count > 4 || (pending.count > 1 && pending.reduce(0, { $0 + $1.byteCount }) > Self.backlogBytes) {
            pending.removeFirst()
        }
        guard !processing else { return }
        processing = true
        // Background priority; a paste waiting on the repository raises it automatically.
        Task(priority: .utility) { await drain() }
    }

    /// Processes snapshots one at a time, off the main actor, preserving order.
    private func drain() async {
        while !pending.isEmpty {
            let snapshot = pending.removeFirst()
            let policy = settings.capturePolicy
            let outcome = await Task.detached(priority: .utility) {
                ClipProcessor.process(snapshot, policy: policy)
            }.value
            switch outcome {
            case .accepted(let clip):
                // Exclusions may have changed while processing; re-check before persisting.
                if let source = clip.metadata.source.bundleID, settings.isExcluded(source) {
                    noteSkip(.excludedApp)
                    continue
                }
                guard status == .capturing else { continue }
                // A privacy marker written just after the text (same change count) still counts.
                if pasteboard.changeCount == snapshot.changeCount,
                   let reason = PasteboardSnapshotReader.privacySkip(on: pasteboard, policy: policy) {
                    noteSkip(reason)
                    continue
                }
                switch await history.insert(clip) {
                case .storageFull: noteSkip(.storageFull)
                case .saved, .refreshed: if lastSkip != nil { lastSkip = nil }
                case .failed: break
                }
            case .rejected(let reason):
                noteSkip(reason)
            }
        }
        processing = false
    }
}
