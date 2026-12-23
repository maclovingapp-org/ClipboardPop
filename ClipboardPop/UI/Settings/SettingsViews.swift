import ClipboardPopCore
import SwiftUI

struct SettingsRoot: View {
    /// Every tab has the same size, so switching tabs never resizes or moves the window;
    /// longer tabs scroll within it.
    static let height: CGFloat = 620

    let tab: SettingsTab
    let model: AppModel

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettings(model: model)
            case .shortcuts: ShortcutSettings(model: model)
            case .history: HistorySettings(model: model)
            case .privacy: PrivacySettings(model: model)
            case .permissions: PermissionsSettings(model: model)
            case .help: HelpSettings(model: model)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Bindable var settings: SettingsStore
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        Form {
            Section {
                Toggle("Save clipboard history", isOn: Binding(
                    get: { settings.captureConsentGiven },
                    set: { $0 ? model.giveCaptureConsent() : model.turnOffHistoryCapture() }
                ))
                Text("When on, ClipboardPop keeps an encrypted history of what you copy from now on. Turning it off stops saving new items; existing history stays until you clear it.")
                    .settingsCaption()
            }

            Section("Return and double-click") {
                Picker("Action", selection: Binding(
                    get: { settings.defaultAction },
                    set: { newValue in
                        settings.defaultAction = newValue
                        if newValue == .paste && !model.permissions.directPasteAvailable {
                            model.permissions.requestAccessibility()
                        }
                    }
                )) {
                    Text("Copy to clipboard").tag(DefaultAction.copy)
                    Text("Paste into the app you were using").tag(DefaultAction.paste)
                }
                .pickerStyle(.radioGroup)
                if settings.defaultAction == .paste && !model.permissions.directPasteAvailable {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Direct Paste needs Accessibility access. Until it's allowed, items are copied and you press ⌘V.")
                            .settingsCaption()
                        Spacer()
                        Button("Set Up…") { model.windows.showSettings(tab: .permissions) }
                    }
                }
            }

            Section("Startup") {
                Toggle("Open ClipboardPop at login", isOn: Binding(
                    get: { model.loginItem.status == .enabled || model.loginItem.status == .requiresApproval },
                    set: { model.loginItem.setEnabled($0) }
                ))
                switch model.loginItem.status {
                case .requiresApproval:
                    HStack {
                        Text("Waiting for your approval in System Settings › General › Login Items.").settingsCaption()
                        Spacer()
                        Button("Open Login Items") { model.loginItem.openSystemSettings() }
                    }
                case .unavailable:
                    Text("macOS can't register this copy of ClipboardPop as a login item. Install it in your Applications folder and try again.")
                        .settingsCaption()
                default:
                    EmptyView()
                }
                if let error = model.loginItem.lastError {
                    Text(error).settingsCaption().foregroundStyle(.orange)
                }
            }

            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    Text("System").tag(AppearanceMode.system)
                    Text("Light").tag(AppearanceMode.light)
                    Text("Dark").tag(AppearanceMode.dark)
                }
                .pickerStyle(.segmented)
            }
        }
        .frame(height: SettingsRoot.height)
        .onAppear { model.loginItem.refresh(); model.permissions.refresh() }
    }
}

// MARK: - Shortcuts

struct ShortcutSettings: View {
    let model: AppModel

    var body: some View {
        Form {
            Section("Open ClipboardPop") {
                LabeledContent("Global shortcut") {
                    ShortcutRecorder(model: model)
                }
                ShortcutStatusView(model: model)
                Text("Shortcuts can conflict with other apps. ClipboardPop never takes over a shortcut another app has registered — it tells you instead. ⇧⌘V is also “Paste and Match Style” in some apps; while ClipboardPop uses it, that command is still available from the app's Edit menu.")
                    .settingsCaption()
                HStack {
                    Button("Use ⇧⌘V") { model.applyShortcut(.defaultShortcut) }
                        .disabled(model.settings.shortcut == .defaultShortcut)
                    Button("Turn Off Shortcut") { model.applyShortcut(nil) }
                        .disabled(model.settings.shortcut == nil)
                    Spacer()
                }
                Text("The menu-bar icon always opens ClipboardPop, even without a shortcut.")
                    .settingsCaption()
            }

            Section("In the history panel") {
                ShortcutRow(keys: "↑ ↓", action: "Choose an item")
                ShortcutRow(keys: "↩", action: "Use the item (Copy or Paste, as set in General)")
                ShortcutRow(keys: "⇧↩", action: "Use as plain text")
                ShortcutRow(keys: "⌥↩", action: "Use the other action (Copy ↔ Paste)")
                ShortcutRow(keys: "⌘1 – ⌘9", action: "Use one of the first nine results")
                ShortcutRow(keys: "Space / ⌘Y", action: "Preview (Space works while search is empty)")
                ShortcutRow(keys: "⌘P", action: "Pin or unpin")
                ShortcutRow(keys: "⌘⌫", action: "Delete the item (while search is empty; not for pinned items)")
                ShortcutRow(keys: "⌘[  ⌘]", action: "Previous / next filter")
                ShortcutRow(keys: "⌘F", action: "Search")
                ShortcutRow(keys: "⌘,", action: "Settings")
                ShortcutRow(keys: "⎋", action: "Close")
            }
        }
        .frame(height: SettingsRoot.height)
    }
}

private struct ShortcutRow: View {
    let keys: String
    let action: String

    var body: some View {
        LabeledContent {
            Text(keys).font(.system(.body, design: .rounded).weight(.medium)).foregroundStyle(.secondary)
        } label: {
            Text(action)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ShortcutStatusView: View {
    let model: AppModel

    var body: some View {
        switch model.hotKey.state {
        case .registered(let s):
            StatusPill(text: "\(HotKeyService.display(s)) is active", tone: .good)
        case .off:
            StatusPill(text: "No global shortcut", tone: .neutral)
        case .conflict(let s):
            VStack(alignment: .leading, spacing: 4) {
                StatusPill(text: "\(HotKeyService.display(s)) is unavailable", tone: .attention)
                Text("Another app already uses this shortcut. Record a different one, or quit the other app and choose “Use ⇧⌘V” again.")
                    .settingsCaption()
            }
        case .failed(let s, let code):
            VStack(alignment: .leading, spacing: 4) {
                StatusPill(text: "\(HotKeyService.display(s)) couldn't be registered", tone: .attention)
                Text("macOS returned error \(code). Try a different shortcut.").settingsCaption()
            }
        }
    }
}

// MARK: - History

struct HistorySettings: View {
    @Bindable var settings: SettingsStore
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        Form {
            Section("Limits") {
                Picker("Keep up to", selection: guarded(\.historyLimit) { limits, v in limits.maxUnpinnedCount = v.rawValue }) {
                    ForEach(HistoryLimit.allCases, id: \.self) { Text("\($0.rawValue.formatted()) items").tag($0) }
                }
                .disabled(!model.history.state.isReady)
                Picker("Remove items after", selection: guarded(\.retention) { limits, v in limits.retention = v.interval }) {
                    Text("1 day").tag(RetentionPeriod.oneDay)
                    Text("7 days").tag(RetentionPeriod.sevenDays)
                    Text("30 days").tag(RetentionPeriod.thirtyDays)
                    Text("Only when a limit is reached").tag(RetentionPeriod.unlimited)
                }
                .disabled(!model.history.state.isReady)
                Picker("Storage limit", selection: guarded(\.storageBudget) { limits, v in limits.budgetBytes = v.bytes }) {
                    ForEach(StorageBudget.allCases, id: \.self) { Text(Formatting.bytes($0.bytes)).tag($0) }
                }
                .disabled(!model.history.state.isReady)
                Picker("Largest single item", selection: $settings.payloadCap) {
                    ForEach(PayloadCap.allCases, id: \.self) { Text(Formatting.bytes($0.bytes)).tag($0) }
                }
                if !model.history.state.isReady {
                    Text("Limits can be changed once history is open, so you can see what a change would remove.")
                        .settingsCaption()
                }
                Text("Item and age limits apply to unpinned items. Pinned items never expire, but they count toward the storage limit and are never removed to make room — if pins fill it, new copies are skipped until you unpin something.")
                    .settingsCaption()
            }

            Section("Storage") {
                if let usage = model.history.usage {
                    LabeledContent("Used") {
                        Text("\(Formatting.bytes(usage.storedBytes)) of \(Formatting.bytes(settings.storageBudget.bytes))")
                    }
                    ProgressView(value: min(Double(usage.storedBytes) / Double(settings.storageBudget.bytes), 1))
                        .accessibilityLabel("Storage used")
                    LabeledContent("Items") {
                        Text(usage.pinnedCount == 0 ? "\(usage.unpinnedCount) (none pinned)" : "\(usage.unpinnedCount + usage.pinnedCount) (\(usage.pinnedCount) pinned, \(Formatting.bytes(usage.pinnedBytes)))")
                    }
                    LabeledContent("Database on disk") { Text(Formatting.bytes(usage.fileBytes)) }
                } else {
                    Text("History isn't open.").settingsCaption()
                }
                if model.history.damagedRecordCount > 0 {
                    HStack {
                        Label("\(model.history.damagedRecordCount) item(s) couldn't be decrypted and are hidden.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Remove") { Task { await model.history.removeDamagedRecords() } }
                    }
                }
            }
            .task { await model.history.refreshUsage() }

            Section("Clear") {
                HStack {
                    Button("Clear Unpinned History…") { model.confirmClearUnpinned() }
                        .disabled(model.history.unpinnedCount == 0)
                    Button("Delete All History…", role: .destructive) { model.confirmDeleteAll() }
                        .disabled(model.history.items.isEmpty)
                    Spacer()
                }
                Toggle("Clear unpinned history when ClipboardPop quits", isOn: $settings.clearUnpinnedOnQuit)
                Text("Runs when you quit normally, log out or restart. If ClipboardPop crashes or is force-quit, history is cleared the next time you quit instead. Clearing history never changes what's on your clipboard right now.")
                    .settingsCaption()
            }
        }
        .frame(height: SettingsRoot.height)
    }
}

extension HistorySettings {
    /// A binding for a limit setting that asks before a change would delete existing items now.
    /// The setting only changes after confirmation, so nothing is evicted while the question is open.
    func guarded<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<SettingsStore, Value>,
                                   apply: @escaping (inout StorageLimits, Value) -> Void) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                guard newValue != settings[keyPath: keyPath] else { return }
                var proposed = settings.storageLimits
                apply(&proposed, newValue)
                let affected = itemsRemoved(by: proposed)
                if affected > 0 && !confirmRemoval(count: affected) { return }
                settings[keyPath: keyPath] = newValue
                Task { await model.history.limitsChanged() }
            }
        )
    }

    /// Unpinned items the given limits would remove now, oldest first (pins are never removed).
    private func itemsRemoved(by limits: StorageLimits) -> Int {
        let unpinned = model.history.items.filter { !$0.isPinned }.sorted { $0.lastUsedAt > $1.lastUsedAt }
        var keep = unpinned
        if let retention = limits.retention {
            let cutoff = Date().addingTimeInterval(-retention)
            keep = keep.filter { $0.lastUsedAt >= cutoff }
        }
        if keep.count > limits.maxUnpinnedCount { keep = Array(keep.prefix(limits.maxUnpinnedCount)) }
        var total = model.history.items.reduce(0) { $0 + $1.storedByteCount }
        let removedSoFar = Set(unpinned.map(\.id)).subtracting(keep.map(\.id))
        total -= unpinned.filter { removedSoFar.contains($0.id) }.reduce(0) { $0 + $1.storedByteCount }
        var removedForBudget = 0
        for item in keep.reversed() where total > limits.budgetBytes {
            total -= item.storedByteCount
            removedForBudget += 1
        }
        return removedSoFar.count + removedForBudget
    }

    private func confirmRemoval(count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Remove \(count) older item\(count == 1 ? "" : "s") now?"
        alert.informativeText = "The new limit applies right away and removes the oldest unpinned items. Pinned items are kept."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension View {
    func settingsCaption() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
