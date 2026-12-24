# Changelog

Each release adds its version and notes at the top. Entries below 1.0.0 (macloving.app) are the earlier
local builds, kept for reference.

## 1.0.2 — 2026-12-24

- Passwords copied from password managers are no longer saved when their "confidential" marker arrives a moment late.
- Copying a very large or badly made web page no longer stalls ClipboardPop.
- Previews and search use less memory with very long text.
- The About window has a new look.

## 1.0.1 — 2026-11-04

- Now built for Apple silicon Macs.

## 1.0.0 — 2026-11-03

- ClipboardPop is now on macloving.app: signed, notarized and kept up to date with Check for Updates….
- A fast, private clipboard history in your menu bar: press ⇧⌘V, search everything you copied and reuse it with Return.
- Your history is encrypted and never leaves your Mac. The only connection is the update check.
- New About window with links to the website, support and privacy policy.
- This version starts with an empty history; earlier test builds keep theirs separately.

## 1.0.12 — 2026-10-14

- Fixed a hard grey square showing at the panel's corners: the panel's shadow and window edge were drawn for a rectangle behind the rounded glass. The panel is now a window macOS rounds itself, with the glass matched to that corner, so the shadow and edge follow the rounded shape in Light, Dark, Reduce Transparency and Increase Contrast.
- The panel's corner radius is now 16 pt (the system's) with the inner surface, search field and rows rescaled to stay nested.

## 1.0.11 — 2026-10-14

- Panel rows now share one leading column, so titles line up for text, links, images and files; metadata, hints and status use slightly larger, more legible type.
- Panel: filters are dimmed and keyboard hints hidden while there's nothing to act on; clearer "History is off" message; "Image · 1200 × 800" titles; search field corners follow the panel's curve.
- Welcome guide: every page uses the same centred layout and reading width, all actions sit in the bottom bar, pages fade out then in (no overlapping text), Direct Paste steps are tucked under "How to allow it", and copy is clearer.
- Settings: tabs switch crisply without cross-fading two forms, Permissions uses standard buttons, and the duplicated "Appearance" heading is gone.

## 1.0.10 — 2026-10-12

- App and menu-bar icons now use a square clipboard, without the "pop" bubble.

## 1.0.9 — 2026-10-12

- New app icon: a warm caramel glass clipboard with a crisp lined sheet, a steel clip and the blue glass "pop", on a calm solid background (Light, Dark and Tinted appearances).
- Matching menu-bar icon: clipboard with lines and the pop dot at its lower-right corner.

## 1.0.8 — 2026-10-12

- Clear Unpinned, Delete All and Reset confirmations now default to Cancel: Return or Escape never deletes; the destructive button must be clicked. Every clear is recorded (counts only) in the system log.

## 1.0.7 — 2026-10-12

- Settings no longer resizes or jumps when switching tabs; every tab uses the same window size.
- ClipboardPop now opens at login by default (set once on first launch; turning it off in Settings › General is remembered).

## 1.0.6 — 2026-10-12

- Closing Settings, the welcome guide or About now frees their memory (a closed Settings window used to keep ~35 MB and keep updating in the background).
- Smoother panel: hovering and scrolling no longer re-render the whole list; filter changes switch instantly; previews load off the main thread and never show the previous item; "5 min ago" times stay current.
- Image thumbnails in the list are decoded at display size off the main thread and released when the panel closes.
- Copying spreadsheet cells, slides or formatted text no longer pulls a rendered picture of the selection onto the main thread; copying an image from a web page saves it as an image.
- Copying the same text again moves the existing item to the top and keeps it as first saved, so a pinned formatted snippet is never replaced by a plain copy.
- Faster launch with large histories (no full-database scan at startup; search index built off the main thread) and much less disk writing once history is full.
- Fixes: selection resets to the top match when you search or change filter; ⌘1–9 and ⌘[ ⌘] work on non-US layouts; "Storage full" clears as soon as there is room; limit changes are only possible while history is open; the shortcut recorder can't trap keys from other windows; damaged items are replaced by fresh copies.

## 1.0.5 — 2026-10-12

- New app icon in the Liquid Glass style: a frosted glass clipboard on a solid neutral background with a single softly tinted glass "pop" — no gradients, with dedicated Dark and Tinted appearances.

## 1.0.4 — 2026-10-12

- More compact history panel: smaller window (376 × 488 pt), tighter rows and slightly smaller text, so more items fit at once.

## 1.0.3 — 2026-10-11

- Builds are now signed with the local Apple Development certificate instead of ad-hoc, so macOS keeps Keychain and Accessibility permissions across updates.
- ClipboardPop now installs and updates at /Applications/ClipboardPop.app; an older copy in ~/Applications is retired automatically.

## 1.0.2 — 2026-10-02

- No change notes were recorded for this release.

## 1.0.1 — 2026-10-02

- Release builds no longer carry the debugger-attach (get-task-allow) entitlement; the release tool now rejects any build with unexpected entitlements.
- Copies made in an excluded app are skipped even if you switch apps immediately afterwards.
- Item actions run one at a time and the panel closes before the clipboard is written, so a held Return can't paste twice.
- Return and ⌘1–9 always act on the results for what you just typed.
- ⌘⌫ deletes only while search is empty and never deletes pinned items.
- Age limits are applied continuously, not just when the panel opens.
- History reopens automatically once the Keychain becomes available after login or unlock.
- Lowering a history limit asks before removing existing items.
- Direct Paste sends ⌘V correctly on keyboard layouts that switch keys while ⌘ is held.
- The installer installs from the checksum-verified ZIP; the release tool never overwrites a shipped release and rolls back a failed commit.

## 1.0.0 — 2026-10-02

- First release: clipboard history in a Liquid Glass panel, opened with ⇧⌘V or from the menu bar.
- Saves text, links, formatted text, images and file references; search, filters (All, Text, Images, Files, Pinned), pins, preview and ⌘1–9 quick pick.
- Copy by default; optional Direct Paste into the previous app with Accessibility access.
- Encrypted local history (AES-256-GCM, key in the login keychain); skips confidential/transient items, excluded apps and likely secrets.
- Limits: 200 unpinned items, 30 days and 250 MB by default, all adjustable; pause saving for 15 minutes, 1 hour or until resumed.

