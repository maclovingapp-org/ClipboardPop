import AppKit
import Observation

/// Tracks when capture should be suspended because the Mac is asleep, displays are asleep,
/// the user switched away (Fast User Switching) or the screen is locked.
///
/// Public mechanisms: NSWorkspace sleep/wake, screens-sleep and session-active notifications.
/// Screen lock has no public API; the `com.apple.screenIsLocked` / `screenIsUnlocked` distributed
/// notifications are a long-standing but undocumented convention, used here as best effort only.
/// Lock also normally sleeps the displays, which the public notifications cover.
@Observable
final class SessionMonitor {
    enum Reason: String, CaseIterable {
        case systemSleep, displaysAsleep, sessionInactive, screenLocked
    }

    private(set) var suspendedReasons: Set<Reason> = []
    var isSuspended: Bool { !suspendedReasons.isEmpty }
    var onChange: (() -> Void)?

    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.willSleepNotification, .systemSleep, active: true)
        observe(ws, NSWorkspace.didWakeNotification, .systemSleep, active: false)
        observe(ws, NSWorkspace.screensDidSleepNotification, .displaysAsleep, active: true)
        observe(ws, NSWorkspace.screensDidWakeNotification, .displaysAsleep, active: false)
        observe(ws, NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, active: true)
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, active: false)
        let dist = DistributedNotificationCenter.default()
        observe(dist, Notification.Name("com.apple.screenIsLocked"), .screenLocked, active: true)
        observe(dist, Notification.Name("com.apple.screenIsUnlocked"), .screenLocked, active: false)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ reason: Reason, active: Bool) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                var reasons = self.suspendedReasons
                if active { reasons.insert(reason) } else { reasons.remove(reason) }
                guard reasons != self.suspendedReasons else { return }
                self.suspendedReasons = reasons
                Log.capture.info("Session suspension: \(reasons.map(\.rawValue).sorted().joined(separator: ","), privacy: .public)")
                self.onChange?()
            }
        }
        tokens.append(token)
    }
}
