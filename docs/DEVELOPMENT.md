# Working on ClipboardPop

## Install and open

Download ClipboardPop from [macloving.app](https://macloving.app), open the DMG and drag it to
Applications. Updates arrive through **Check for Updates…** in the menu-bar menu.

The first launch shows a short welcome guide. Later launches start quietly in the menu bar.

## Using it

| Key | Action |
|---|---|
| ⇧⌘V | Open / close ClipboardPop (configurable in Settings › Shortcuts) |
| type | Search text, links, file names and source apps |
| ↑ ↓, ⌘↑ ⌘↓ | Choose an item |
| ↩ / double-click | Default action: **Copy** (or **Paste**, if you enable Direct Paste) |
| ⇧↩ | Plain-text variant · ⌥↩ the other action (Copy ↔ Paste) |
| ⌘1 – ⌘9 | Use one of the first nine results |
| Space (empty search) / ⌘Y | Inert preview |
| ⌘P · ⌘⌫ | Pin / unpin · delete (⌘⌫ only while search is empty; pinned items are deleted from the item menu) |
| ⌘[ ⌘] | Previous / next filter (All, Text, Images, Files, Pinned) |
| ⌘F · ⌘, · ⎋ | Search · Settings · close |

**Focus rules.** The search field has focus whenever the panel opens. ↑/↓, Return, Escape and the
⌘ shortcuts above are handled by the panel; every other key types into search. While an input
method is composing text (e.g. Bangla, Japanese), all keys go to the input method. Space opens the
preview only when the search field is empty. The panel never activates ClipboardPop, so the app you
were using stays frontmost; clicking anywhere else closes the panel.

**Copy vs Direct Paste.** By default, choosing an item puts it on the clipboard and you press ⌘V.
Direct Paste is optional: after you enable it and grant Accessibility access, ClipboardPop writes
the item, confirms the previous app is frontmost, and sends one ⌘V to that app's process only. If
focus can't be confirmed, the app quit, permission was revoked or a secure text field is active,
the item stays copied and a short notice says why. ClipboardPop reports "Paste sent", never
"pasted": there's no reliable way to confirm another app accepted it without inspecting it.

## Defaults and limits

200 unpinned items · 30 days · 250 MB total (pins included) · 20 MB per item. Settings offer
50/100/200/500/1,000 items; 1 day, 7 days, 30 days or "only when a limit is reached"; 100 MB–1 GB;
5–50 MB per item. A limit change that would remove existing items asks first. Pins never expire and are never deleted to make room; if pins fill the storage
limit, new copies are skipped with a quiet status until you make space.

Pause saving indefinitely (persists across relaunch), for 15 minutes or for 1 hour (explicit expiry,
resumes automatically). Optional "clear unpinned history when ClipboardPop quits" (off by default;
doesn't run if the app crashes or is force-quit).

## Permissions on this Mac

| Permission | Status |
|---|---|
| Clipboard access (macOS "Paste from Other Apps") | Read from `NSPasteboard.accessBehavior`. On the test Mac it reported **Allowed** (no prompt). Where macOS asks or denies, ClipboardPop stops reading and explains System Settings › Privacy & Security › Paste from Other Apps. |
| Accessibility | **Optional** — only for Direct Paste, requested only after you opt in. |
| Keychain | The app's own item. Developer ID updates keep access without asking. |
| Login item | On by default (`SMAppService.mainApp`, registered once on first launch); turn it off in Settings › General and it stays off. |

Not requested: Screen Recording, Input Monitoring, Full Disk Access, Automation, notifications,
camera, microphone, contacts, administrator access. See
[docs/PRIVACY-AND-SECURITY.md](PRIVACY-AND-SECURITY.md) for exactly what is stored,
what is and isn't encrypted, marker handling and deletion caveats.

## Development

```bash
scripts/build.sh            # Debug build: separate "ClipboardPop Dev" app id, data and keychain item
scripts/test.sh             # Core tests + warnings-as-errors Release build
xcodegen generate           # regenerate ClipboardPop.xcodeproj from project.yml
swift scripts/make-artwork.swift   # regenerate icon layers and menu-bar icons
```

Testing flags (any build): `--ephemeral` runs with a throwaway folder, in-memory key and separate
preferences (never live history or the Keychain); `--consent` pre-accepts saving in that sandbox;
`--benchmark` runs the performance harness and exits. `scripts/dev-fixture-copies.swift` writes
synthetic items to the clipboard and `scripts/dev-toggle-panel.swift` opens the panel of an
ephemeral instance. With `--ephemeral`, `--pasteboard <name>` watches a private named pasteboard instead
of the real clipboard (pair it with fixture writers for visual review). Debug builds also accept
`--snapshots <dir>`, `--keep-panel-open`, `--simulate-reduce-transparency` and
`--simulate-increase-contrast`. Ephemeral-only distributed notifications
(`<bundle id>.test.togglePanel`, `showSettings`, `showAbout`, `showOnboarding`, `showToast`) drive
windows for visual review.

### Architecture

```
Packages/ClipboardPopCore     UI-independent, unit tested
  Capture/   PasteboardSnapshotReader (main actor, bounded reads, markers first),
             ClipProcessor (off-main: classify, secrets, images, canonical key), PasteboardWriter
  Crypto/    PayloadCipher (AES-GCM + HMAC via HKDF), MasterKeyStore (Keychain / in-memory)
  Storage/   HistoryRepository (actor; SQLite, transactions, migrations, limits)
  Search/    SearchEngine (folded, NFC-normalised UTF-8 + memmem)
  Policy/    SecretDetector, DirectPastePlanner · Settings/ preference & shortcut models
ClipboardPop (app)
  App/       AppDelegate, AppModel (composition root), Benchmark
  Services/  CaptureCoordinator, HistoryStore, HotKeyService (Carbon bridge), DirectPasteService,
             PermissionCenter, LoginItemService, SessionMonitor, SettingsStore, ThumbnailCache
  UI/        Panel (NSPanel + NSGlassEffectView host, SwiftUI content), Settings, Onboarding,
             Menu (status item), Components (design system, shortcut recorder, toast)
```

**Why SQLite.** History needs transactional, bounded storage of opaque encrypted blobs, explicit
eviction, incremental vacuum so the file shrinks, WAL size limits, and a schema version
(`PRAGMA user_version`) independent of the app version. SwiftData/Core Data would add an object
graph we don't need and less control over file growth; the system `libsqlite3` gives exactly this.

**Capture.** macOS has no clipboard-change notification, so ClipboardPop compares
`NSPasteboard.changeCount` every 0.5 s (timer tolerance 0.25 s) **only while saving is eligible**;
paused, off, locked, asleep or access-denied means no timer. Data is read only when the count
changes, on the main actor (an AppKit-safe context; these reads are synchronous IPC and are kept
bounded rather than pretended async), and discarded if the count changed during the read. All
conversion, hashing, thumbnailing, encryption and storage happen off the main actor. Copies made
faster than the polling interval can replace each other, so history is best effort. ClipboardPop's
own writes are suppressed by exact change count, each consumed once.

## Verification and measurements

See docs/VERIFICATION.md for what was verified, how, measured performance
and the known limitations.
