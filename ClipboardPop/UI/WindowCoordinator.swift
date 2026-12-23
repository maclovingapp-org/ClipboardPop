import AppKit
import MaclovingKit
import SwiftUI

enum SettingsTab: Int, CaseIterable {
    case general, shortcuts, history, privacy, permissions, help

    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .history: "History"
        case .privacy: "Privacy"
        case .permissions: "Permissions"
        case .help: "Help"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .history: "clock.arrow.circlepath"
        case .privacy: "hand.raised"
        case .permissions: "lock.shield"
        case .help: "questionmark.circle"
        }
    }
}

enum OnboardingPage: Int, CaseIterable {
    case welcome, privacy, directPaste, ready
}

/// Owns Settings and Onboarding, and opens the shared About window. ClipboardPop is a menu-bar app; while one of these
/// windows is open it temporarily becomes a regular app (Dock icon, ⌘-Tab, menu bar) so keyboard
/// focus and accessibility behave like any other window, then returns to the menu bar only.
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private unowned let model: AppModel
    private var settingsWindow: NSWindow?
    private var settingsTabs: NSTabViewController?
    private var onboardingWindow: NSWindow?
    let onboardingState = OnboardingState()

    init(model: AppModel) {
        self.model = model
    }

    var hasOpenWindow: Bool {
        [settingsWindow, onboardingWindow].contains { $0?.isVisible == true }
    }

    // MARK: Settings

    func showSettings(tab: SettingsTab? = nil) {
        model.closePanel()
        if settingsWindow == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            // No crossfade: two forms fading over each other read as a jumble; tabs switch crisply.
            tabs.transitionOptions = [.allowUserInteraction]
            for item in SettingsTab.allCases {
                let host = NSHostingController(rootView: SettingsRoot(tab: item, model: model))
                host.sizingOptions = .preferredContentSize
                host.title = item.title
                let tabItem = NSTabViewItem(viewController: host)
                tabItem.label = item.title
                tabItem.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title)
                tabs.addTabViewItem(tabItem)
            }
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.title = SettingsTab.general.title
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("ClipboardPopSettings")
            // The autosave restores the last position; the size is always the fixed Settings size
            // (keeping the window's top edge where it was).
            let top = window.frame.maxY
            window.setContentSize(NSSize(width: 580, height: SettingsRoot.height))
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
            settingsTabs = tabs
            settingsWindow = window
        }
        if let tab { settingsTabs?.selectedTabViewItemIndex = tab.rawValue }
        present(settingsWindow, center: settingsWindow?.frameAutosaveName.isEmpty ?? true)
    }

    // MARK: Onboarding

    func showOnboarding(page: OnboardingPage = .welcome) {
        model.closePanel()
        onboardingState.page = page
        if onboardingWindow == nil {
            let host = NSHostingController(rootView: OnboardingView(model: model, state: onboardingState))
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.title = "Welcome to ClipboardPop"
            window.isMovableByWindowBackground = true
            window.setContentSize(NSSize(width: 620, height: 600))
            window.isReleasedWhenClosed = false
            window.delegate = self
            onboardingWindow = window
            window.center()
        }
        present(onboardingWindow, center: false)
    }

    func closeOnboarding() {
        onboardingWindow?.close()
    }

    // MARK: About

    /// The shared Macloving About window (icon, name, version, copyright, links).
    func showAbout() {
        model.closePanel()
        MaclovingAbout.show()
    }

    // MARK: Presentation

    private func present(_ window: NSWindow?, center: Bool) {
        guard let window else { return }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if center { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Closed windows are released, not hidden: a kept Settings window held ~40 MB of SwiftUI
    /// state and kept re-rendering for history changes while invisible. Reopening rebuilds it
    /// (position is restored from the frame autosave).
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboardingWindow { model.onboardingClosed() }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window.delegate = nil
            window.contentViewController = nil
            if window === self.settingsWindow { self.settingsWindow = nil; self.settingsTabs = nil }
            if window === self.onboardingWindow { self.onboardingWindow = nil }
            if !self.hasOpenWindow { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
