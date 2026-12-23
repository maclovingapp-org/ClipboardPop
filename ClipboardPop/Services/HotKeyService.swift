import AppKit
import Carbon.HIToolbox
import ClipboardPopCore
import Observation

/// Registers exactly one global shortcut with the Carbon Event Manager.
///
/// `RegisterEventHotKey` is a legacy API, but it remains the public, narrowly scoped way to
/// receive one key combination system-wide without Input Monitoring permission or an event tap
/// that sees every keystroke. It is isolated in this file so it can be replaced if Apple ships a
/// successor. Registration fails (rather than stealing) when another app already owns the combo.
@Observable
final class HotKeyService {
    enum RegistrationState: Equatable {
        case off
        case registered(KeyShortcut)
        /// Another app registered the same combination first.
        case conflict(KeyShortcut)
        case failed(KeyShortcut, OSStatus)
    }

    private(set) var state: RegistrationState = .off
    @ObservationIgnored var onPress: (() -> Void)?

    @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    nonisolated static let signature: OSType = 0x4350_4F50 // "CPOP"

    /// Tries to register `shortcut`. On failure the previous registration is restored, so a
    /// rejected change never leaves the user without a working shortcut.
    @discardableResult
    func register(_ shortcut: KeyShortcut?) -> RegistrationState {
        installHandlerIfNeeded()
        let previous = state
        unregisterCurrent()
        guard let shortcut else {
            state = .off
            return state
        }
        let result = registerCarbon(shortcut)
        switch result {
        case .registered:
            state = result
        default:
            // Restore what worked before, but report the failure for this attempt.
            if case .registered(let old) = previous, old != shortcut, case .registered = registerCarbon(old) {
                state = .registered(old)
            } else {
                state = result
            }
            return result
        }
        return state
    }

    private func registerCarbon(_ shortcut: KeyShortcut) -> RegistrationState {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(shortcut.keyCode, Self.carbonModifiers(shortcut.modifiers), id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            hotKeyRef = ref
            Log.app.info("Global shortcut registered")
            return .registered(shortcut)
        }
        Log.app.error("Global shortcut registration failed: \(status, privacy: .public)")
        return status == OSStatus(eventHotKeyExistsErr) ? .conflict(shortcut) : .failed(shortcut, status)
    }

    private func unregisterCurrent() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard hotKeyID.signature == HotKeyService.signature else { return OSStatus(eventNotHandledErr) }
            let service = Unmanaged<HotKeyService>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { service.onPress?() }
            return noErr
        }, 1, &spec, context, &handlerRef)
    }

    static func carbonModifiers(_ m: KeyShortcut.Modifiers) -> UInt32 {
        var flags: UInt32 = 0
        if m.contains(.command) { flags |= UInt32(cmdKey) }
        if m.contains(.shift) { flags |= UInt32(shiftKey) }
        if m.contains(.option) { flags |= UInt32(optionKey) }
        if m.contains(.control) { flags |= UInt32(controlKey) }
        return flags
    }

    static func modifiers(from flags: NSEvent.ModifierFlags) -> KeyShortcut.Modifiers {
        var m: KeyShortcut.Modifiers = []
        if flags.contains(.command) { m.insert(.command) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.control) { m.insert(.control) }
        return m
    }

    /// The label printed on the key in the user's current keyboard layout (e.g. "Z" on QWERTZ).
    static func keyName(for keyCode: UInt32) -> String {
        if let fixed = KeyCodes.name(for: keyCode), fixed.count > 1 || !fixed.first!.isLetter && !fixed.first!.isNumber { return fixed }
        if let char = KeyboardLayout.character(for: UInt16(keyCode)), !char.isEmpty,
           !char.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return char.uppercased()
        }
        return KeyCodes.name(for: keyCode) ?? "Key \(keyCode)"
    }

    static func display(_ shortcut: KeyShortcut) -> String {
        shortcut.displayString(keyName: keyName(for: shortcut.keyCode))
    }

    static func accessibilityLabel(_ shortcut: KeyShortcut) -> String {
        shortcut.accessibilityLabel(keyName: keyName(for: shortcut.keyCode))
    }
}

/// Translates key codes using the active keyboard layout (Text Input Sources).
enum KeyboardLayout {
    /// - Parameter modifierState: Carbon modifier bits shifted right by 8, as UCKeyTranslate expects.
    static func character(for keyCode: UInt16, modifierState: UInt32 = 0) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), modifierState, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        }
    }

    /// The key code that produces `character` *with Command held* in the current layout, so ⌘V
    /// is right on non-QWERTY layouts, including "… – QWERTY ⌘" layouts that switch keymaps for ⌘.
    static func keyCodeWithCommand(for character: Character) -> UInt16? {
        let target = String(character).lowercased()
        let command = UInt32((cmdKey >> 8) & 0xFF)
        for code in UInt16(0)..<UInt16(128) where self.character(for: code, modifierState: command)?.lowercased() == target {
            return code
        }
        return nil
    }
}

/// Reads the user's enabled macOS keyboard shortcuts (read-only) so conflicts can be explained.
enum SystemShortcuts {
    static func enabled() -> [KeyShortcut: String] {
        guard let raw = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any] else {
            return [:]
        }
        var result: [KeyShortcut: String] = [:]
        for (key, value) in raw {
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool) == true || (entry["enabled"] as? Int) == 1,
                  let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int], params.count >= 3,
                  params[1] >= 0, params[1] < 0xFFFF else { continue }
            let flags = NSEvent.ModifierFlags(rawValue: UInt(params[2]))
            let shortcut = KeyShortcut(keyCode: UInt32(params[1]), modifiers: HotKeyService.modifiers(from: flags))
            result[shortcut] = names[Int(key) ?? -1] ?? "a macOS keyboard shortcut"
        }
        return result
    }

    private static let names: [Int: String] = [
        28: "saving a screenshot", 29: "copying a screenshot", 30: "saving a screenshot of an area",
        31: "copying a screenshot of an area", 184: "the Screenshot toolbar", 64: "Spotlight", 65: "Finder search",
        60: "switching input sources", 61: "switching input sources", 32: "Mission Control", 33: "Application windows",
        36: "showing the Desktop", 52: "showing the Dock", 163: "Notification Center", 162: "Do Not Disturb",
        79: "moving between Spaces", 81: "moving between Spaces", 7: "keyboard focus in the menu bar", 8: "keyboard focus in the Dock",
    ]
}
