<p align="center">
  <a href="https://macloving.app/apps/clipboardpop"><img src="docs/icon.png" width="128" height="128" alt="ClipboardPop app icon"></a>
</p>

<h1 align="center">ClipboardPop for Mac</h1>

<p align="center"><strong>A fast, private clipboard history in your menu bar.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/clipboardpop"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/clipboardpop">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Find anything you copied, reuse it in a keystroke, and keep it encrypted on your own Mac.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

ClipboardPop remembers what you copy so you can use it again. Press ⇧⌘V wherever you are, type a few letters and press Return.

It's for anyone who copies things all day and has lost something by copying over it. Saving stays off until you agree to it, and only what you copy after that is kept.

Use it to:

- Get back something you copied earlier
- Stop retyping what you paste every day
- Copy sensitive things without keeping a record of them

## Features

- **Instant search:** Finds text, links, file names and the app an item came from as you type.
- **More than text:** Keeps plain and formatted text, links, images and references to files.
- **Pins:** Pinned items never expire and stay put when you clear your history.
- **Filters:** Narrow the list to Text, Images, Files or Pinned with ⌘[ and ⌘].
- **Direct Paste:** An optional mode that drops the item straight into the app you were using.
- **Skips secrets:** Ignores password managers, items marked confidential, and text that looks like a key or card number.
- **Pause saving:** Stop saving for 15 minutes, for an hour, or until you turn it back on.
- **Your limits:** Choose how many items to keep, for how long, and how much space they can use.

## Install

1. [Download ClipboardPop](https://macloving.app/download/clipboardpop) from macloving.app.
2. Open the disk image and drag ClipboardPop to Applications.
3. Open it. ClipboardPop checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

### Permissions

| Permission | Why |
| --- | --- |
| Accessibility | Optional. Direct Paste needs it to send one ⌘V to the app you were using, and ClipboardPop asks only after you turn that on. |
| Paste from Other Apps | macOS decides whether apps can read the clipboard. If this is set to ask or deny, ClipboardPop stops saving and shows you where to allow it. |
| Login Items | Opens ClipboardPop at login so the shortcut always works. It's on from the first launch, and once you turn it off in Settings it stays off. |

## Privacy

- **Network:** The only connection is the signed update check to macloving.app. No clipboard content is ever sent, and link previews and icons are never fetched. No accounts, analytics or sync.
- **Your data:** History stays in a private folder on your Mac, encrypted with AES-256-GCM. The key is kept in your login keychain, and if the keychain is locked nothing is saved.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Will it catch every password I copy?

No. It depends on apps marking their copies, and the check for keys and card numbers is a best effort. Pause or delete anything it misses.

### Is anything stored unencrypted?

Only timestamps, pin status, sizes and a keyed fingerprint for spotting duplicates, so the list can be ordered and limited. None of that is your content.

### Why wasn't something I copied saved?

The usual causes are an item over the size limit, an unsupported type, or two copies within half a second, when macOS only reports the last one.

### Does clearing history empty the clipboard too?

No. Whatever is on the clipboard now stays there. Settings has a separate Clear Clipboard Now button.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/ClipboardPop.git
cd ClipboardPop
open ClipboardPop.xcodeproj
```

Pick the **ClipboardPop** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/ClipboardPop/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [Capture Duo](https://macloving.app/apps/captureduo): Record your screen and yourself, then edit or share it.
- [ChatBase](https://macloving.app/apps/chatbase): Messenger and Instagram messages in one Mac window.
- [Laterly](https://github.com/maclovingapp-org/Laterly): Save links to read later, and keep a clean copy of every article on your Mac.
- [MailSure](https://github.com/maclovingapp-org/MailSure): Find out whether an email address will bounce before you send to it.

See [all apps](https://macloving.app/apps).

## License

ClipboardPop is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and ClipboardPop names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
