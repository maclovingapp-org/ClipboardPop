import AppKit
import ClipboardPopCore
import SwiftUI

/// Records a replacement global shortcut. While recording, a *local* event monitor (our own
/// window only) reads the next key press; the current global shortcut is suspended so it can be
/// re-entered. Validation explains conflicts instead of silently accepting or replacing them.
struct ShortcutRecorder: View {
    let model: AppModel
    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?
    @State private var closeObserver: (any NSObjectProtocol)?
    @State private var previous: KeyShortcut?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                recording ? stop(restore: true) : start()
            } label: {
                HStack(spacing: 6) {
                    if recording {
                        Image(systemName: "record.circle").foregroundStyle(.red)
                        Text("Type a shortcut…")
                    } else if let s = model.settings.shortcut {
                        Text(HotKeyService.display(s)).font(.system(.body, design: .rounded).weight(.semibold))
                    } else {
                        Text("Record Shortcut")
                    }
                }
                .frame(minWidth: 130)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(recording ? "Recording. Press the new shortcut, or Escape to cancel." : "Global shortcut: \(model.settings.shortcut.map(HotKeyService.accessibilityLabel) ?? "none"). Click to change.")
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 300, alignment: .trailing)
            }
        }
        .onDisappear { if recording { stop(restore: true) } }
    }

    private func start() {
        problem = nil
        previous = model.settings.shortcut
        model.hotKey.register(nil) // let the current combination be typed again
        recording = true
        let window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            // Only keys typed in this Settings window are captured; everything else passes through.
            guard window == nil || event.window === window else { return event }
            handle(event)
            return nil
        }
        // Closing the window mid-recording must not leave the monitor or a disabled shortcut behind.
        // ...nor switching away from it, which would leave the global shortcut off meanwhile.
        if let window {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { if recording { stop(restore: true) } }
            }
        }
    }

    private func stop(restore: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        recording = false
        if restore { model.hotKey.register(previous) }
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == UInt16(KeyCodes.escape) && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            stop(restore: true)
            return
        }
        let candidate = KeyShortcut(keyCode: UInt32(event.keyCode), modifiers: HotKeyService.modifiers(from: event.modifierFlags))
        if let issue = ShortcutValidator.validate(candidate, systemShortcuts: SystemShortcuts.enabled()) {
            problem = "\(HotKeyService.display(candidate)): \(issue.message)"
            NSSound.beep()
            return // keep recording so the user can try another
        }
        stop(restore: false)
        switch model.applyShortcut(candidate) {
        case .registered:
            problem = nil
        case .conflict:
            problem = "Another app already uses \(HotKeyService.display(candidate)). Your previous shortcut is still active."
            model.hotKey.register(previous)
        case .failed(_, let code):
            problem = "macOS couldn't register \(HotKeyService.display(candidate)) (error \(code)). Your previous shortcut is still active."
            model.hotKey.register(previous)
        case .off:
            break
        }
    }
}
