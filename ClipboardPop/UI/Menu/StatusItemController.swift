import AppKit
import ClipboardPopCore

/// The menu-bar item: status, Open, Pause/Resume, Clear Unpinned, Settings, About, Quit.
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private unowned let model: AppModel
    private let menu = NSMenu()

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.setAccessibilityLabel("ClipboardPop")
        item.behavior = []
        refreshIcon()
    }

    /// Icon reflects paused/off states so they are visible without opening anything.
    private var shownIconName: String?

    func refreshIcon() {
        let name: String
        let description: String
        switch model.capture.status {
        case .capturing, .suspended:
            name = "MenuBarIcon"
            description = "ClipboardPop"
        case .paused:
            name = "MenuBarIconPaused"
            description = "ClipboardPop, paused"
        default:
            name = "MenuBarIconOff"
            description = "ClipboardPop, not saving"
        }
        guard name != shownIconName else { return }
        shownIconName = name
        let image = NSImage(named: name)
        image?.isTemplate = true
        image?.accessibilityDescription = description
        item.button?.image = image
        item.button?.toolTip = description
    }

    var buttonFrameOnScreen: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let open = NSMenuItem(title: "Open ClipboardPop", action: #selector(openPanel), keyEquivalent: "")
        open.target = self
        if let shortcut = model.settings.shortcut, case .registered = model.hotKey.state {
            open.keyEquivalent = HotKeyService.keyName(for: shortcut.keyCode).lowercased()
            open.keyEquivalentModifierMask = Self.flags(shortcut.modifiers)
            if open.keyEquivalent.count != 1 { open.keyEquivalent = ""; open.title += "  (\(HotKeyService.display(shortcut)))" }
        }
        menu.addItem(open)
        menu.addItem(.separator())

        switch model.capture.status {
        case .paused:
            menu.addItem(action("Resume Saving", #selector(resume)))
        case .notConsented:
            menu.addItem(action("Turn On History…", #selector(turnOn)))
        default:
            let pause = NSMenuItem(title: "Pause Saving", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(action("Until I Resume", #selector(pauseIndefinitely)))
            sub.addItem(action("For 15 Minutes", #selector(pause15)))
            sub.addItem(action("For 1 Hour", #selector(pause60)))
            pause.submenu = sub
            pause.isEnabled = model.capture.status != .storageLocked
            menu.addItem(pause)
        }
        let clear = action("Clear Unpinned History…", #selector(clearUnpinned))
        clear.isEnabled = model.history.unpinnedCount > 0
        menu.addItem(clear)
        menu.addItem(.separator())

        let settings = action("Settings…", #selector(openSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(action("Help & Permissions", #selector(openHelp)))
        menu.addItem(action("About ClipboardPop", #selector(openAbout)))
        let updates = action("Check for Updates…", #selector(checkForUpdates))
        updates.isEnabled = model.macloving != nil
        menu.addItem(updates)
        menu.addItem(.separator())
        let quit = action("Quit ClipboardPop", #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private var statusTitle: String {
        var line: String
        switch model.capture.status {
        case .capturing: line = "Saving history"
        case .paused(let until): line = until.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Paused"
        case .notConsented: line = "History is off"
        case .clipboardAccessDenied, .clipboardAccessAsks: line = "Clipboard access is off"
        case .storageLocked: line = "History is locked"
        case .suspended: line = "Waiting (screen locked or asleep)"
        }
        if model.history.storageFull { line += " · Storage full" }
        if case .conflict = model.hotKey.state { line += " · Shortcut unavailable" }
        return line
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    static func flags(_ m: KeyShortcut.Modifiers) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if m.contains(.command) { f.insert(.command) }
        if m.contains(.shift) { f.insert(.shift) }
        if m.contains(.option) { f.insert(.option) }
        if m.contains(.control) { f.insert(.control) }
        return f
    }

    // MARK: Actions

    @objc private func openPanel() {
        // Let the menu finish closing so the previously active app is frontmost again.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.model.showPanel(from: self.buttonFrameOnScreen.map { .statusItem($0) } ?? .shortcut)
        }
    }

    @objc private func resume() { model.capture.resume() }
    @objc private func turnOn() { model.windows.showOnboarding(page: .privacy) }
    @objc private func pauseIndefinitely() { model.capture.pause(for: nil) }
    @objc private func pause15() { model.capture.pause(for: 15 * 60) }
    @objc private func pause60() { model.capture.pause(for: 60 * 60) }
    @objc private func clearUnpinned() { model.confirmClearUnpinned() }
    @objc private func openSettings() { model.windows.showSettings() }
    @objc private func openHelp() { model.windows.showSettings(tab: .permissions) }
    @objc private func openAbout() { model.windows.showAbout() }
    @objc private func checkForUpdates() { model.macloving?.updates.checkForUpdates() }
    @objc private func quit() { NSApp.terminate(nil) }
}
