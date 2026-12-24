import AppKit
import ClipboardPopCore
import Observation

/// State and keyboard behaviour for the history panel.
@Observable
final class PanelViewModel {
    var query = "" {
        didSet { if query != oldValue && !resetting { selectFirstOnNextResults = true; scheduleSearch(debounce: true) } }
    }
    var filter: HistoryFilter = .all {
        didSet { if filter != oldValue && !resetting { selectFirstOnNextResults = true; scheduleSearch(debounce: false) } }
    }
    private(set) var results: [ClipSummary] = [] {
        didSet {
            let firstNine = Array(results.prefix(9).map(\.id))
            if firstNine != quickPickIDs { quickPickIDs = firstNine }
        }
    }
    /// The ids reachable with ⌘1–⌘9. Kept separately so rows below the ninth don't re-render
    /// (and VoiceOver labels stay stable) when items are inserted above them.
    private(set) var quickPickIDs: [UUID] = []
    var selectedID: UUID?
    var previewID: UUID?
    /// "Now" for relative times ("5 min ago") and the footer's recent-skip note; refreshed on open
    /// and once a minute while the panel is visible, never while it is hidden.
    private(set) var referenceDate = Date()
    var confirmingClear = false
    /// Incremented to ask the search field to take focus.
    private(set) var focusRequest = 0
    /// Incremented when keyboard navigation should scroll the selection into view.
    private(set) var scrollRequest = 0
    var isOpen = false

    @ObservationIgnored var requestClose: (() -> Void)?
    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// True between a query change and its results being applied.
    @ObservationIgnored private var searchPending = false
    @ObservationIgnored private var lastRevision = -1
    @ObservationIgnored private var resetting = false
    /// A new query or filter moves the selection to the top match (an off-screen selection could
    /// otherwise be copied or deleted). History changes keep the current selection.
    @ObservationIgnored private var selectFirstOnNextResults = false
    @ObservationIgnored private var clockTimer: Timer?

    init(model: AppModel) {
        self.model = model
    }

    // MARK: Lifecycle

    func prepareForOpen() {
        isOpen = true
        searchTask?.cancel()
        searchPending = false
        // Reset without triggering a search per property; one recompute below covers both.
        resetting = true
        query = ""
        filter = .all
        resetting = false
        previewID = nil
        confirmingClear = false
        referenceDate = Date()
        recomputeNow()
        selectedID = results.first?.id
        scrollRequest &+= 1
        startClock()
    }

    func didClose() {
        isOpen = false
        searchTask?.cancel()
        clockTimer?.invalidate()
        clockTimer = nil
        previewID = nil
        confirmingClear = false
        // Release the row views (and their thumbnails) while hidden; the next open rebuilds them.
        results = []
    }

    private func startClock() {
        clockTimer?.invalidate()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.referenceDate = Date() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    func shortcutNumber(for id: UUID) -> Int? {
        quickPickIDs.firstIndex(of: id).map { $0 + 1 }
    }

    func focusSearch() { focusRequest &+= 1 }

    /// Called when history changes while the panel is open.
    func historyChanged() {
        guard isOpen, model.history.revision != lastRevision else { return }
        scheduleSearch(debounce: false)
    }

    // MARK: Search

    private func scheduleSearch(debounce: Bool) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            searchPending = false
            recomputeNow()
            return
        }
        searchPending = true
        let entries = model.history.searchEntries
        let filter = filter
        let revision = model.history.revision
        searchTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(40)) }
            guard !Task.isCancelled else { return }
            // Runs off the main actor and inherits this task's cancellation.
            let ids = await SearchEngine.searchInBackground(entries, query: trimmed, filter: filter)
            guard let self, !Task.isCancelled, let ids else { return }
            self.searchPending = false
            self.apply(ids: ids, revision: revision)
        }
    }

    /// Makes sure results reflect the current query before acting on a selection
    /// (search is in-memory and takes well under a millisecond, so this is safe on the main actor).
    private func flushPendingSearch() {
        guard searchPending else { return }
        searchTask?.cancel()
        searchPending = false
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let ids = SearchEngine.search(model.history.searchEntries, query: trimmed, filter: filter) ?? []
        apply(ids: ids, revision: model.history.revision)
    }

    private func recomputeNow() {
        let items = model.history.items
        results = items.filter { filter.includes(kind: $0.kind, isPinned: $0.isPinned) }
        lastRevision = model.history.revision
        reconcileSelection()
    }

    private func apply(ids: [UUID], revision: Int) {
        let byID = Dictionary(uniqueKeysWithValues: model.history.items.map { ($0.id, $0) })
        results = ids.compactMap { byID[$0] }
        lastRevision = revision
        reconcileSelection()
    }

    private func reconcileSelection() {
        if let previewID, !results.contains(where: { $0.id == previewID }) { self.previewID = nil }
        if selectFirstOnNextResults {
            selectFirstOnNextResults = false
            selectedID = results.first?.id
            scrollRequest &+= 1
            return
        }
        if let selectedID, results.contains(where: { $0.id == selectedID }) { return }
        selectedID = results.first?.id
    }

    var selectedSummary: ClipSummary? {
        guard let selectedID else { return nil }
        return results.first { $0.id == selectedID }
    }

    // MARK: Navigation

    func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        let current = selectedID.flatMap { id in results.firstIndex { $0.id == id } } ?? -1
        let next = min(max(current + delta, 0), results.count - 1)
        selectedID = results[next].id
        scrollRequest &+= 1
        if previewID != nil { previewID = selectedID }
    }

    func cycleFilter(_ delta: Int) {
        let all = HistoryFilter.allCases
        let index = all.firstIndex(of: filter) ?? 0
        filter = all[(index + delta + all.count) % all.count]
    }

    func togglePreview() {
        if previewID != nil {
            previewID = nil
        } else {
            previewID = selectedID
        }
    }

    // MARK: Actions

    enum Activation {
        case primary          // the configured default action
        case alternate        // the other one (copy ↔ paste)
        case plainText        // default action, plain text variant
    }

    func activate(_ id: UUID?, _ kind: Activation = .primary) {
        guard let id else { return }
        let paste = model.settings.defaultAction == .paste
        let action: AppModel.ItemAction = switch kind {
        case .primary: paste ? .paste : .copy
        case .alternate: paste ? .copy : .paste
        case .plainText: paste ? .pastePlainText : .copyPlainText
        }
        Task { await model.perform(action, on: id) }
    }

    func quickPick(_ index: Int) {
        flushPendingSearch()
        guard index < results.count else { return }
        activate(results[index].id)
    }

    // MARK: Keyboard

    /// Handles panel shortcuts; returns false to let the key reach the search field.
    func handleKey(_ event: NSEvent) -> Bool {
        // Never interfere with an input method that is composing text. (The event's own window:
        // NSApp.keyWindow can be nil for this non-activating panel.)
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }

        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case 125: // ↓
            if flags.contains(.command) { selectEdge(last: true) } else { moveSelection(1) }
            return true
        case 126: // ↑
            if flags.contains(.command) { selectEdge(last: false) } else { moveSelection(-1) }
            return true
        case 121: moveSelection(8); return true  // page down
        case 116: moveSelection(-8); return true // page up
        case 36, 76: // return / enter
            if confirmingClear || event.isARepeat { return true }
            flushPendingSearch()
            if flags.contains(.shift) { activate(selectedID, .plainText) }
            else if flags.contains(.option) { activate(selectedID, .alternate) }
            else { activate(selectedID) }
            return true
        case 53: // escape
            if previewID != nil { previewID = nil }
            else if confirmingClear { confirmingClear = false }
            else { requestClose?() }
            return true
        case 49 where flags.isEmpty && query.isEmpty: // space previews while search is empty
            togglePreview()
            return true
        default:
            break
        }

        guard flags.contains(.command) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Standard editing in the search field, independent of main-menu routing while ClipboardPop is inactive.
        let editActions: [String: Selector] = [
            "v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)),
            "a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:")),
        ]
        if flags == .command, let action = editActions[key] {
            let before = NSPasteboard.general.changeCount
            let handled = NSApp.sendAction(action, to: nil, from: nil)
            // Copy/cut of search text is ClipboardPop's own write, not something to save. With nothing
            // selected there is no write, and the current change may be another app's unsaved copy.
            if key == "c" || key == "x", NSPasteboard.general.changeCount != before { model.capture.noteSelfWrite(changeCount: NSPasteboard.general.changeCount) }
            return handled
        }
        // ⌘1–⌘9 and ⌘[ ⌘] by physical key, so they work on AZERTY and other layouts too.
        if flags == .command, let digit = Self.digitKeyCodes[event.keyCode] {
            quickPick(digit - 1)
            return true
        }
        if flags == .command, event.keyCode == 33 { cycleFilter(-1); return true } // [
        if flags == .command, event.keyCode == 30 { cycleFilter(1); return true }  // ]
        switch (key, flags) {
        case ("f", .command):
            focusSearch(); return true
        case (",", .command):
            requestClose?()
            model.windows.showSettings()
            return true
        case ("y", .command):
            togglePreview(); return true
        case ("p", .command):
            if let selected = selectedSummary { Task { await model.history.togglePinned(selected.id) } }
            return true
        default:
            break
        }
        // ⌘⌫ deletes the selected item only while search is empty (otherwise it edits the field).
        // Pinned items are protected from this shortcut; use the item's menu to delete them.
        if event.keyCode == 51, flags == .command, query.isEmpty, let selected = selectedSummary {
            if selected.isPinned { NSSound.beep() } else { deleteWithSelectionRepair(selected.id) }
            return true
        }
        if key == "w" && flags == .command {
            requestClose?(); return true
        }
        return false
    }

    /// ANSI key codes of the 1–9 keys.
    private static let digitKeyCodes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    private func selectEdge(last: Bool) {
        selectedID = last ? results.last?.id : results.first?.id
        scrollRequest &+= 1
    }

    func deleteWithSelectionRepair(_ id: UUID) {
        if let index = results.firstIndex(where: { $0.id == id }) {
            let neighbor = results.indices.contains(index + 1) ? results[index + 1].id : (index > 0 ? results[index - 1].id : nil)
            selectedID = neighbor
        }
        if previewID == id { previewID = nil }
        Task { await model.history.delete(id) }
    }
}
