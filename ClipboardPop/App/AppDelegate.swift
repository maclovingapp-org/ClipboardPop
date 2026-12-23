import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var termSource: (any DispatchSourceSignal)?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--benchmark") {
            Benchmark.runAndExit()
            return
        }
        NSApp.mainMenu = MainMenu.make()
        #if DEBUG
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--snapshots"), index + 1 < args.count, args.contains("--ephemeral") {
            let model = AppModel()
            self.model = model
            model.settings.hasCompletedOnboarding = true
            model.start()
            Task {
                await SnapshotHarness.run(model: model, outputDirectory: URL(filePath: args[index + 1]))
                exit(0)
            }
            return
        }
        #endif
        installTerminationSignalHandler()
        let model = AppModel()
        self.model = model
        model.start()
        Log.app.info("Launched \(AppInfo.version, privacy: .public)")
    }

    /// Double-clicking the app while it runs opens Settings (the history panel lives on the shortcut and menu bar).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { model?.windows.showSettings() }
        return true
    }

    /// Shutdown work runs on the repository actor (never the main actor) and is awaited with a
    /// bounded wait, so quitting can't deadlock however `terminate:` was triggered.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !isTerminating else { return .terminateNow }
        isTerminating = true
        let work = model.shutdownWork()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await work()
            done.signal()
        }
        if done.wait(timeout: .now() + 3) == .timedOut {
            Log.app.error("Shutdown work timed out")
        }
        return .terminateNow
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// The local install script stops a running copy with SIGTERM; treat it like Quit so the
    /// database is checkpointed and "clear on quit" still runs.
    private func installTerminationSignalHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            // Leave the dispatch block first; terminate from a plain run-loop turn.
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        source.resume()
        termSource = source
    }
}

enum MainMenu {
    /// A standard menu bar, shown while a Settings/Onboarding/About window is open. The Edit
    /// menu also gives text fields their normal ⌘C/⌘V/⌘A/⌘Z behaviour.
    static func make() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About ClipboardPop", action: #selector(AppDelegate.showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(AppDelegate.checkForUpdates), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide ClipboardPop", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ClipboardPop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window
        return main
    }
}

extension AppDelegate {
    /// App-menu targets, reached through the responder chain via the application delegate.
    @objc func showAbout() { model?.windows.showAbout() }
    @objc func showSettings() { model?.windows.showSettings() }
    @objc func checkForUpdates() { model?.macloving?.updates.checkForUpdates() }
}
