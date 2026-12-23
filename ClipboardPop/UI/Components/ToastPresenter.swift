import AppKit
import SwiftUI

/// A brief, non-activating confirmation ("Copied") that never takes focus or clicks.
final class ToastPresenter {
    private var panel: NSPanel?
    private var host: NSHostingView<ToastView>?
    private var hideTask: Task<Void, Never>?

    func show(_ message: String, symbol: String = "checkmark.circle.fill", near frame: NSRect?) {
        hideTask?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let content = ToastView(message: message, symbol: symbol)
        let host: NSHostingView<ToastView>
        if let existing = self.host {
            existing.rootView = content
            host = existing
        } else {
            host = NSHostingView(rootView: content)
            panel.contentView = host
            self.host = host
        }
        let size = host.fittingSize
        let anchor = frame ?? (NSScreen.main?.visibleFrame ?? .zero)
        let origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.minY + min(120, anchor.height * 0.25))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.1 : 0.16
            panel.animator().alphaValue = 1
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let duration: Duration = message.count > 40 ? .seconds(3.2) : .seconds(1.3)
        hideTask = Task { [weak self, weak panel] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.1 : 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: nil)
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled, self != nil else { return }
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        return panel
    }
}

struct ToastView: View {
    let message: String
    let symbol: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(symbol.contains("exclamation") ? Color.orange : Color.green)
            Text(message)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 380)
        .glassEffect(.regular, in: .capsule)
        .padding(12)
    }
}
