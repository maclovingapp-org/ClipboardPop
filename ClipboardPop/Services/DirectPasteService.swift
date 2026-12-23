import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ClipboardPopCore

/// Sends one ⌘V to the app the user was working in. Never types characters, reads documents,
/// or uses AppleScript.
///
/// The history panel never activates ClipboardPop, so the target app normally stays frontmost.
/// Events are posted to the target's process ID only, so a paste can never land in an unrelated
/// app; when focus cannot be confirmed the item stays copied and the user is told why.
final class DirectPasteService {
    struct Target {
        let app: NSRunningApplication
        var pid: pid_t { app.processIdentifier }
        var name: String { app.localizedName ?? "the previous app" }
    }

    enum Outcome {
        /// The keystroke was delivered. Whether the app accepted it cannot be observed without
        /// intrusive inspection, so the UI only says the paste was sent.
        case sent(appName: String)
        case fallback(DirectPasteFallback)
    }

    private(set) var target: Target?

    /// Called as the panel opens, before any ClipboardPop UI could change the frontmost app.
    func recordTarget() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              front.bundleIdentifier != AppInfo.bundleID else {
            target = nil
            return
        }
        target = Target(app: front)
    }

    func conditions(requested: Bool, permissionGranted: Bool) -> DirectPasteConditions {
        DirectPasteConditions(
            requested: requested,
            permissionGranted: permissionGranted,
            hasTarget: target != nil,
            targetIsRunning: target.map { !$0.app.isTerminated } ?? false,
            targetIsClipboardPop: target?.app.bundleIdentifier == AppInfo.bundleID,
            secureInputActive: IsSecureEventInputEnabled()
        )
    }

    /// Precondition: the pasteboard already holds the item and the panel has been ordered out.
    func sendPaste() async -> Outcome {
        guard let target else { return .fallback(.noTarget) }
        guard !target.app.isTerminated else { return .fallback(.targetQuit) }

        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
            target.app.activate()
            guard await waitUntilFrontmost(target.pid, timeout: .milliseconds(900)) else {
                Log.paste.info("Direct paste fell back: activation not confirmed")
                return .fallback(.activationFailed)
            }
        }
        // Wait (bounded) until none of our windows still holds key focus.
        for _ in 0..<20 where NSApp.windows.contains(where: \.isKeyWindow) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Re-validate right before acting: permission or focus may have changed.
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else { return .fallback(.permissionMissing) }
        guard !target.app.isTerminated else { return .fallback(.targetQuit) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return .fallback(.activationFailed) }
        guard !IsSecureEventInputEnabled() else { return .fallback(.secureInput) }

        let keyCode = CGKeyCode(KeyboardLayout.keyCodeWithCommand(for: "v") ?? UInt16(kVK_ANSI_V))
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .fallback(.permissionMissing)
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(target.pid)
        up.postToPid(target.pid)
        Log.paste.info("Direct paste sent")
        return .sent(appName: target.name)
    }

    /// Bounded, state-driven wait: returns as soon as the target is frontmost, or false after `timeout`.
    private func waitUntilFrontmost(_ pid: pid_t, timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
}
