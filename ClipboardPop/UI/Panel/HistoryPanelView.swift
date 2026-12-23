import ClipboardPopCore
import SwiftUI

struct HistoryPanelView: View {
    let model: AppModel
    @Bindable var viewModel: PanelViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let blocked = PanelState.blocked(model: model) != nil
        VStack(spacing: 0) {
            VStack(spacing: DS.Space.s) {
                SearchBar(viewModel: viewModel)
                // Filters do nothing until there is history to filter.
                FilterBar(viewModel: viewModel, pinnedCount: model.history.pinnedCount)
                    .disabled(blocked)
                    .opacity(blocked ? 0.45 : 1)
            }
            .padding(.horizontal, DS.Space.panelInset)
            .padding(.top, DS.Space.panelInset)
            .padding(.bottom, DS.Space.s)

            content
                .contentSurface()
                .padding(.horizontal, DS.Space.panelInset)

            PanelFooter(model: model, viewModel: viewModel, showsHints: !blocked && !viewModel.results.isEmpty)
        }
        .overlay {
            ZStack {
                if let id = viewModel.previewID, let summary = model.history.items.first(where: { $0.id == id }) {
                    ClipPreviewView(summary: summary, model: model, viewModel: viewModel)
                        .padding(DS.Space.panelInset)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            // Animate opening and closing only; moving between items with the preview open is instant.
            .animation(DS.gentle(reduceMotion), value: viewModel.previewID == nil)
        }
        .onChange(of: model.history.revision) { viewModel.historyChanged() }
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
        if let blocked = PanelState.blocked(model: model) {
            StateMessageView(state: blocked, model: model)
        } else if viewModel.results.isEmpty {
            StateMessageView(state: PanelState.empty(model: model, viewModel: viewModel), model: model)
        } else {
            VStack(spacing: 0) {
                if let banner = PanelState.banner(model: model) {
                    StatusBanner(banner: banner, model: model)
                }
                HistoryList(model: model, viewModel: viewModel)
            }
        }
    }
}

/// The scrolling list. Its own view so that changes elsewhere in the panel (status, banner,
/// preview) don't re-evaluate it, and it re-evaluates only for results, selection and scrolling.
private struct HistoryList: View {
    let model: AppModel
    let viewModel: PanelViewModel

    var body: some View {
        let selectedID = viewModel.selectedID
        let now = viewModel.referenceDate
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: DS.Space.rowSpacing) {
                    ForEach(viewModel.results) { summary in
                        HistoryRowView(
                            summary: summary,
                            shortcutNumber: viewModel.shortcutNumber(for: summary.id),
                            isSelected: summary.id == selectedID,
                            now: now,
                            model: model,
                            viewModel: viewModel
                        )
                    }
                }
                .padding(DS.Space.xs)
            }
            .scrollIndicators(.automatic)
            .onChange(of: viewModel.scrollRequest) {
                guard let id = viewModel.selectedID else { return }
                proxy.scrollTo(id)
            }
            .accessibilityLabel("Clipboard history")
        }
    }
}

// MARK: - States

enum PanelState: Equatable {
    case consentNeeded
    case keychainWaiting
    case keychainDenied
    case keyMissing
    case keyMismatch
    case damaged
    case newerVersion
    case failed(String)
    case loading
    case clipboardDenied
    case clipboardAsks
    case paused(Date?)
    case nothingYet
    case noMatches(String)
    case noPinned
    case emptyFilter(HistoryFilter)

    /// States that replace the list entirely.
    static func blocked(model: AppModel) -> PanelState? {
        switch model.history.state {
        case .loading: return .loading
        case .keychainUnavailable(let error):
            return error == .accessDenied ? .keychainDenied : .keychainWaiting
        case .keyMissing: return .keyMissing
        case .keyMismatch: return .keyMismatch
        case .damaged: return .damaged
        case .newerVersion: return .newerVersion
        case .failed(let message): return .failed(message)
        case .ready: break
        }
        if !model.settings.captureConsentGiven && model.history.items.isEmpty { return .consentNeeded }
        return nil
    }

    static func empty(model: AppModel, viewModel: PanelViewModel) -> PanelState {
        let query = viewModel.query.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty { return .noMatches(query) }
        if viewModel.filter == .pinned { return .noPinned }
        if viewModel.filter != .all && !model.history.items.isEmpty { return .emptyFilter(viewModel.filter) }
        switch model.capture.status {
        case .clipboardAccessDenied: return .clipboardDenied
        case .clipboardAccessAsks: return .clipboardAsks
        case .paused(let until): return .paused(until)
        default: return .nothingYet
        }
    }

    /// A slim notice above a non-empty list.
    static func banner(model: AppModel) -> PanelState? {
        switch model.capture.status {
        case .clipboardAccessDenied: .clipboardDenied
        case .clipboardAccessAsks: .clipboardAsks
        case .paused(let until): .paused(until)
        case .notConsented: .consentNeeded
        default: nil
        }
    }
}

struct StateMessageView: View {
    let state: PanelState
    let model: AppModel

    var body: some View {
        VStack(spacing: DS.Space.m) {
            Spacer(minLength: 0)
            SymbolTile(systemName: symbol, tint: tint, size: DS.Size.stateTile)
            VStack(spacing: DS.Space.xs + 2) {
                Text(title)
                    .font(DS.Font.stateTitle)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(DS.Font.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 280)
            actions
            Spacer(minLength: 0)
        }
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .consentNeeded:
            Button("Review & Turn On History") { model.windows.showOnboarding(page: .privacy) }
                .buttonStyle(.glassProminent)
        case .keychainWaiting, .keychainDenied:
            Button("Try Again") { Task { await model.reloadHistory() } }
                .buttonStyle(.glassProminent)
        case .keyMissing, .keyMismatch, .damaged, .newerVersion, .failed:
            HStack {
                Button("Try Again") { Task { await model.reloadHistory() } }
                    .buttonStyle(.glass)
                Button("Reset History…") { model.confirmResetHistory() }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
            }
        case .clipboardDenied, .clipboardAsks:
            Button("Open System Settings") { model.permissions.openPasteboardSettings() }
                .buttonStyle(.glassProminent)
        case .paused:
            Button("Resume Saving") { model.capture.resume() }
                .buttonStyle(.glassProminent)
        default:
            EmptyView()
        }
    }

    private var symbol: String {
        switch state {
        case .consentNeeded: "clipboard"
        case .keychainWaiting, .keychainDenied, .keyMissing, .keyMismatch: "key.fill"
        case .damaged, .failed, .newerVersion: "exclamationmark.triangle"
        case .loading: "hourglass"
        case .clipboardDenied, .clipboardAsks: "hand.raised"
        case .paused: "pause.circle"
        case .nothingYet: "doc.on.clipboard"
        case .noMatches: "magnifyingglass"
        case .noPinned: "pin"
        case .emptyFilter(let f): f.symbol
        }
    }

    private var tint: Color {
        switch state {
        case .keychainDenied, .keyMissing, .keyMismatch, .damaged, .failed, .newerVersion, .clipboardDenied: .orange
        case .paused: .secondary
        default: .accentColor
        }
    }

    private var title: String {
        switch state {
        case .consentNeeded: "History is off"
        case .loading: "Opening history…"
        case .keychainWaiting: "Waiting for Keychain access"
        case .keychainDenied: "Keychain access was denied"
        case .keyMissing: "History key is missing"
        case .keyMismatch: "History can't be unlocked"
        case .damaged: "History file is damaged"
        case .newerVersion: "Made by a newer ClipboardPop"
        case .failed: "History couldn't be opened"
        case .clipboardDenied: "Clipboard access is off"
        case .clipboardAsks: "macOS asks before each read"
        case .paused: "Saving is paused"
        case .nothingYet: "Nothing copied yet"
        case .noMatches(let q): "No matches for “\(q)”"
        case .noPinned: "No pinned items"
        case .emptyFilter(let f): "No \(f.title.lowercased()) yet"
        }
    }

    private var message: String {
        switch state {
        case .consentNeeded:
            "Nothing is saved until you turn history on. Everything ClipboardPop saves is encrypted and stays on this Mac."
        case .loading:
            "If macOS asks whether ClipboardPop may use its keychain item, choose Always Allow."
        case .keychainWaiting:
            "Your history is encrypted with a key in your login keychain. If macOS shows a Keychain prompt, choose Always Allow. Nothing is saved until the key is available."
        case .keychainDenied:
            "ClipboardPop needs its key to read or save encrypted history. Nothing has been deleted. Try again and choose Always Allow in the Keychain prompt."
        case .keyMissing:
            "Encrypted history exists, but its key is no longer in your keychain, so it can't be read. Nothing has been deleted. Reset history to start fresh."
        case .keyMismatch:
            "The key in your keychain doesn't match this history (for example after restoring from another Mac). Nothing has been deleted."
        case .damaged:
            "The history database can't be read. Reset history to start a new, empty one."
        case .newerVersion:
            "This history was written by a newer version of ClipboardPop. Install that version again to use it."
        case .failed(let message):
            message
        case .clipboardDenied:
            "macOS is set to deny ClipboardPop clipboard access. Allow it in System Settings › Privacy & Security › Paste from Other Apps."
        case .clipboardAsks:
            "macOS is set to ask every time ClipboardPop reads the clipboard, so automatic history would prompt constantly. Choose Allow for ClipboardPop in System Settings › Privacy & Security › Paste from Other Apps."
        case .paused(let until):
            until.map { "Copies aren't being saved until \($0.formatted(date: .omitted, time: .shortened))." } ?? "Copies aren't being saved until you resume."
        case .nothingYet:
            "Copy text, a link, an image or files and it'll appear here. Things copied before history was turned on aren't included."
        case .noMatches:
            "Try fewer or different words. Search looks at text, links, file names and source apps."
        case .noPinned:
            "Pin items you reuse. Pinned items are kept when history is cleared or expires."
        case .emptyFilter:
            "Nothing in this category yet."
        }
    }
}

struct StatusBanner: View {
    let banner: PanelState
    let model: AppModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(DS.Font.body)
                .lineLimit(2)
            Spacer(minLength: DS.Space.s)
            if let action = actionTitle {
                Button(action) { perform() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s)
        .background(tint.opacity(0.10))
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch banner {
        case .paused: "pause.circle.fill"
        case .consentNeeded: "clipboard"
        default: "hand.raised.fill"
        }
    }

    private var tint: Color {
        if case .paused = banner { return .secondary }
        return .orange
    }

    private var text: String {
        switch banner {
        case .paused(let until): until.map { "Paused until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Saving is paused"
        case .clipboardDenied: "Clipboard access is off — new copies aren't saved."
        case .clipboardAsks: "macOS asks before each read — new copies aren't saved."
        case .consentNeeded: "History is off — new copies aren't saved."
        default: ""
        }
    }

    private var actionTitle: String? {
        switch banner {
        case .paused: "Resume"
        case .clipboardDenied, .clipboardAsks: "Fix…"
        case .consentNeeded: "Turn On…"
        default: nil
        }
    }

    private func perform() {
        switch banner {
        case .paused: model.capture.resume()
        case .clipboardDenied, .clipboardAsks: model.permissions.openPasteboardSettings()
        case .consentNeeded: model.windows.showOnboarding(page: .privacy)
        default: break
        }
    }
}

// MARK: - Footer

struct PanelFooter: View {
    let model: AppModel
    @Bindable var viewModel: PanelViewModel
    /// Keyboard hints only make sense when there are items to act on.
    var showsHints = true

    var body: some View {
        Group {
            if viewModel.confirmingClear {
                confirmBar
            } else {
                regular
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs + 2)
        .frame(minHeight: 32)
    }

    private var regular: some View {
        HStack(spacing: DS.Space.m) {
            if showsHints {
                HStack(spacing: DS.Space.s + 2) {
                    hint("↩", model.settings.defaultAction == .paste ? "Paste" : "Copy")
                    hint("⇧↩", "Plain")
                    hint("⌘1–9", nil)
                }
                .font(DS.Font.meta)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Return to \(model.settings.defaultAction == .paste ? "paste" : "copy"), Shift Return for plain text, Command 1 through 9 for the first nine items")
            }

            Spacer(minLength: 0)

            statusLabel

            Menu {
                PauseMenuItems(model: model)
                Divider()
                Button("Clear Unpinned History…") { viewModel.confirmingClear = true }
                    .disabled(model.history.unpinnedCount == 0)
                Divider()
                Button("Settings…") {
                    viewModel.requestClose?()
                    model.windows.showSettings()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .accessibilityLabel("More")
        }
    }

    private func hint(_ key: String, _ label: String?) -> some View {
        HStack(spacing: DS.Space.xs - 1) {
            Text(key).fontWeight(.semibold)
            if let label { Text(label) }
        }
    }

    @ViewBuilder private var statusLabel: some View {
        let (text, color) = statusText
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).lineLimit(1)
        }
        .font(DS.Font.meta)
        .foregroundStyle(.secondary)
        .help(skipHelp ?? text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(text)")
    }

    private var statusText: (String, Color) {
        if model.history.storageFull { return ("Storage full", .orange) }
        switch model.capture.status {
        case .capturing:
            if let skip = model.capture.lastSkip, viewModel.referenceDate.timeIntervalSince(skip.date) < 120, let note = Self.skipNote(skip.reason) {
                return (note, .secondary)
            }
            return ("Saving", .green)
        case .paused: return ("Paused", .secondary)
        case .notConsented: return ("History off", .secondary)
        case .clipboardAccessDenied, .clipboardAccessAsks: return ("Access off", .orange)
        case .storageLocked: return ("Locked", .orange)
        case .suspended: return ("Waiting", .secondary)
        }
    }

    private var skipHelp: String? {
        if model.history.storageFull {
            return "The last copy didn't fit in the storage limit. Unpin or delete items, or raise the limit in Settings › History."
        }
        return nil
    }

    static func skipNote(_ reason: CaptureSkipReason) -> String? {
        switch reason {
        case .concealed: "Skipped a confidential item"
        case .excludedApp: "Skipped an excluded app"
        case .likelySecret: "Skipped a likely secret"
        case .tooLarge, .imageTooLarge: "Last copy too large"
        case .storageFull: "Storage full"
        case .tooManyItems: "Too many items to save"
        case .filePromise: "File promise not saved"
        default: nil
        }
    }

    private var confirmBar: some View {
        HStack(spacing: DS.Space.s) {
            Text(model.history.unpinnedCount == 1 ? "Clear 1 unpinned item? Pins stay." : "Clear \(model.history.unpinnedCount) unpinned items? Pins stay.")
                .font(DS.Font.body)
                .lineLimit(2)
            Spacer(minLength: DS.Space.s)
            Button("Cancel") { viewModel.confirmingClear = false }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            Button("Clear", role: .destructive) {
                viewModel.confirmingClear = false
                Log.storage.notice("Clear unpinned confirmed in panel")
                Task { await model.history.clearUnpinned() }
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
        }
        .controlSize(.small)
    }
}

/// Pause / resume commands shared by the panel and menu-bar menus.
struct PauseMenuItems: View {
    let model: AppModel

    var body: some View {
        switch model.capture.status {
        case .paused:
            Button("Resume Saving") { model.capture.resume() }
        case .notConsented:
            Button("Turn On History…") { model.windows.showOnboarding(page: .privacy) }
        default:
            Button("Pause Saving") { model.capture.pause(for: nil) }
            Button("Pause for 15 Minutes") { model.capture.pause(for: 15 * 60) }
            Button("Pause for 1 Hour") { model.capture.pause(for: 60 * 60) }
        }
    }
}
