import Foundation
import Testing
@testable import ClipboardPopCore

@Suite("Search")
struct SearchTests {
    let entries: [SearchEntry] = [
        SearchEntry(id: UUID(), kind: .text, isPinned: false, text: ("Café Résumé notes")),
        SearchEntry(id: UUID(), kind: .link, isPinned: true, text: ("https://github.com/apple/swift\ngithub.com")),
        SearchEntry(id: UUID(), kind: .files, isPinned: false, text: ("Quarterly Report.pdf\nFinder")),
        SearchEntry(id: UUID(), kind: .image, isPinned: false, text: ("image\nPNG\nPreview")),
        SearchEntry(id: UUID(), kind: .text, isPinned: false, text: ("আমার সোনার বাংলা")),
    ]

    @Test func diacriticAndCaseInsensitive() {
        #expect(SearchEngine.search(entries, query: "cafe resume", filter: .all) == [entries[0].id])
        #expect(SearchEngine.search(entries, query: "GITHUB", filter: .all) == [entries[1].id])
    }

    @Test func allTermsMustMatch() {
        #expect(SearchEngine.search(entries, query: "quarterly pdf", filter: .all) == [entries[2].id])
        #expect(SearchEngine.search(entries, query: "quarterly png", filter: .all) == [])
    }

    @Test func filtersApply() {
        #expect(SearchEngine.search(entries, query: "", filter: .text)?.count == 3) // text + link + bangla
        #expect(SearchEngine.search(entries, query: "", filter: .pinned) == [entries[1].id])
        #expect(SearchEngine.search(entries, query: "", filter: .images) == [entries[3].id])
        #expect(SearchEngine.search(entries, query: "", filter: .files) == [entries[2].id])
    }

    @Test func banglaSearch() {
        #expect(SearchEngine.search(entries, query: "বাংলা", filter: .all) == [entries[4].id])
    }

    @Test func normalizationFormsMatch() {
        // "é" precomposed vs. "e" + combining acute must match either way.
        let decomposed = SearchEntry(id: UUID(), kind: .text, isPinned: false, text: "Cafe\u{301} society")
        #expect(SearchEngine.search([decomposed], query: "café", filter: .all)?.count == 1)
        #expect(SearchEngine.search([decomposed], query: "CAFE", filter: .all)?.count == 1)
        let emoji = SearchEntry(id: UUID(), kind: .text, isPinned: false, text: "launch 🚀 day")
        #expect(SearchEngine.search([emoji], query: "🚀", filter: .all)?.count == 1)
    }

    @Test func thousandRecordsSearchQuickly() {
        let big = (0..<1000).map { i in
            SearchEntry(id: UUID(), kind: .text, isPinned: false, text: ("record \(i) " + String(repeating: "lorem ipsum dolor sit amet ", count: 140)))
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = SearchEngine.search(big, query: "record 999 amet", filter: .all) }
        #expect(elapsed < .milliseconds(100), "search took \(elapsed)")
    }
}

@Suite("Policies")
struct PolicyTests {
    @Test func pauseStates() {
        let now = Date()
        #expect(!PauseState.running.isPaused(at: now))
        #expect(PauseState.indefinitely.isPaused(at: now))
        #expect(PauseState.until(now.addingTimeInterval(60)).isPaused(at: now))
        #expect(!PauseState.until(now.addingTimeInterval(-1)).isPaused(at: now))
        #expect(PauseState.until(now.addingTimeInterval(-1)).normalized(at: now) == .running)
        #expect(PauseState.indefinitely.normalized(at: now) == .indefinitely)
    }

    @Test func pauseStateRoundTripsThroughCodable() throws {
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for state in [PauseState.running, .indefinitely, .until(date)] {
            let data = try JSONEncoder().encode(state)
            #expect(try JSONDecoder().decode(PauseState.self, from: data) == state)
        }
    }

    @Test func directPasteDecisions() {
        let ok = DirectPasteConditions(requested: true, permissionGranted: true, hasTarget: true, targetIsRunning: true, targetIsClipboardPop: false, secureInputActive: false)
        #expect(DirectPastePlanner.decide(ok) == .paste)
        var c = ok; c.requested = false
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.notEnabled))
        c = ok; c.permissionGranted = false
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.permissionMissing))
        c = ok; c.hasTarget = false
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.noTarget))
        c = ok; c.targetIsRunning = false
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.targetQuit))
        c = ok; c.targetIsClipboardPop = true
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.targetIsClipboardPop))
        c = ok; c.secureInputActive = true
        #expect(DirectPastePlanner.decide(c) == .copyOnly(.secureInput))
    }

    @Test func shortcutValidation() {
        #expect(ShortcutValidator.validate(.defaultShortcut) == nil)
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: KeyCodes.v, modifiers: [.shift])) == .needsModifier)
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: KeyCodes.v, modifiers: [])) == .needsModifier)
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: 0x6F, modifiers: [])) == nil) // F12 alone is fine
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: KeyCodes.v, modifiers: [.command])) == .reservedBySystem("Paste"))
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: KeyCodes.space, modifiers: [.command])) == .conflictsWithMacOSShortcut("Spotlight"))
        #expect(ShortcutValidator.validate(KeyShortcut(keyCode: KeyCodes.comma, modifiers: [.command])) == .usedByClipboardPop("Settings"))
        let custom = KeyShortcut(keyCode: KeyCodes.b, modifiers: [.command, .option])
        #expect(ShortcutValidator.validate(custom, systemShortcuts: [custom: "Custom macOS action"]) == .conflictsWithMacOSShortcut("Custom macOS action"))
    }

    @Test func shortcutDisplay() {
        #expect(KeyShortcut.defaultShortcut.displayString() == "⇧⌘V")
        #expect(KeyShortcut.defaultShortcut.accessibilityLabel() == "Shift Command V")
    }

    @Test func filterMembership() {
        #expect(HistoryFilter.text.includes(kind: .link, isPinned: false))
        #expect(HistoryFilter.text.includes(kind: .richText, isPinned: false))
        #expect(!HistoryFilter.text.includes(kind: .image, isPinned: false))
        #expect(HistoryFilter.pinned.includes(kind: .image, isPinned: true))
    }

    @Test func textPreviewDropsLeadingBlankLinesAndLimitsLines() {
        let text = "\n\n   \nFirst\n" + (1...20).map { "line \($0)" }.joined(separator: "\n")
        let preview = TextAnalysis.preview(of: text)
        #expect(preview.hasPrefix("First"))
        #expect(preview.split(separator: "\n").count == TextAnalysis.previewLineLimit)
    }
}
