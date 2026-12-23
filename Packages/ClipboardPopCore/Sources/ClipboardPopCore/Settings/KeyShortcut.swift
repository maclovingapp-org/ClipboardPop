import Foundation

/// A global keyboard shortcut: a Carbon virtual key code plus modifiers.
public struct KeyShortcut: Sendable, Codable, Hashable {
    public struct Modifiers: OptionSet, Sendable, Codable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)

        /// Display order used by macOS: ⌃ ⌥ ⇧ ⌘.
        public var symbols: String {
            var s = ""
            if contains(.control) { s += "⌃" }
            if contains(.option) { s += "⌥" }
            if contains(.shift) { s += "⇧" }
            if contains(.command) { s += "⌘" }
            return s
        }

        public var spokenNames: [String] {
            var names: [String] = []
            if contains(.control) { names.append("Control") }
            if contains(.option) { names.append("Option") }
            if contains(.shift) { names.append("Shift") }
            if contains(.command) { names.append("Command") }
            return names
        }
    }

    public var keyCode: UInt32
    public var modifiers: Modifiers

    public init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// ⌘⇧V — the default, registered only if no other app already owns it.
    public static let defaultShortcut = KeyShortcut(keyCode: KeyCodes.v, modifiers: [.command, .shift])

    /// e.g. "⇧⌘V" using US key names; the app substitutes the active layout's key label.
    public func displayString(keyName: String? = nil) -> String {
        modifiers.symbols + (keyName ?? KeyCodes.name(for: keyCode) ?? "Key \(keyCode)")
    }

    public func accessibilityLabel(keyName: String? = nil) -> String {
        (modifiers.spokenNames + [keyName ?? KeyCodes.name(for: keyCode) ?? "key \(keyCode)"]).joined(separator: " ")
    }
}

/// Carbon virtual key codes (ANSI positions) and fallback display names.
public enum KeyCodes {
    public static let a: UInt32 = 0x00, s: UInt32 = 0x01, d: UInt32 = 0x02, f: UInt32 = 0x03
    public static let h: UInt32 = 0x04, g: UInt32 = 0x05, z: UInt32 = 0x06, x: UInt32 = 0x07
    public static let c: UInt32 = 0x08, v: UInt32 = 0x09, b: UInt32 = 0x0B, q: UInt32 = 0x0C
    public static let w: UInt32 = 0x0D, e: UInt32 = 0x0E, r: UInt32 = 0x0F, y: UInt32 = 0x10
    public static let t: UInt32 = 0x11, o: UInt32 = 0x1F, u: UInt32 = 0x20, i: UInt32 = 0x22
    public static let p: UInt32 = 0x23, l: UInt32 = 0x25, j: UInt32 = 0x26, k: UInt32 = 0x28
    public static let n: UInt32 = 0x2D, m: UInt32 = 0x2E
    public static let returnKey: UInt32 = 0x24, tab: UInt32 = 0x30, space: UInt32 = 0x31
    public static let delete: UInt32 = 0x33, escape: UInt32 = 0x35, grave: UInt32 = 0x32
    public static let comma: UInt32 = 0x2B, period: UInt32 = 0x2F

    private static let names: [UInt32: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z", 0x07: "X",
        0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y",
        0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=",
        0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U",
        0x21: "[", 0x22: "I", 0x23: "P", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";",
        0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x32: "`",
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋", 0x75: "⌦",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7",
        0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14",
        0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟",
    ]

    public static func name(for keyCode: UInt32) -> String? { names[keyCode] }

    public static let functionKeys: Set<UInt32> = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]
}

/// Validates a candidate global shortcut before ClipboardPop tries to register it.
public enum ShortcutValidator {
    public enum Problem: Sendable, Equatable {
        case needsModifier
        case reservedBySystem(String)
        case usedByClipboardPop(String)
        case conflictsWithMacOSShortcut(String)

        public var message: String {
            switch self {
            case .needsModifier:
                "Use at least one of ⌘, ⌥ or ⌃ so normal typing isn't intercepted."
            case .reservedBySystem(let name):
                "macOS reserves this for \(name)."
            case .usedByClipboardPop(let name):
                "ClipboardPop already uses this for \(name)."
            case .conflictsWithMacOSShortcut(let name):
                "This is the macOS shortcut for \(name). Change it in System Settings first, or pick another."
            }
        }
    }

    /// Shortcuts macOS itself handles regardless of user settings.
    static let reserved: [KeyShortcut: String] = [
        KeyShortcut(keyCode: KeyCodes.tab, modifiers: [.command]): "switching apps",
        KeyShortcut(keyCode: KeyCodes.tab, modifiers: [.command, .shift]): "switching apps",
        KeyShortcut(keyCode: KeyCodes.q, modifiers: [.command]): "quitting apps",
        KeyShortcut(keyCode: KeyCodes.w, modifiers: [.command]): "closing windows",
        KeyShortcut(keyCode: KeyCodes.h, modifiers: [.command]): "hiding apps",
        KeyShortcut(keyCode: KeyCodes.m, modifiers: [.command]): "minimizing windows",
        KeyShortcut(keyCode: KeyCodes.c, modifiers: [.command]): "Copy",
        KeyShortcut(keyCode: KeyCodes.v, modifiers: [.command]): "Paste",
        KeyShortcut(keyCode: KeyCodes.x, modifiers: [.command]): "Cut",
        KeyShortcut(keyCode: KeyCodes.z, modifiers: [.command]): "Undo",
        KeyShortcut(keyCode: KeyCodes.a, modifiers: [.command]): "Select All",
        KeyShortcut(keyCode: KeyCodes.escape, modifiers: [.command, .option]): "Force Quit",
        KeyShortcut(keyCode: KeyCodes.grave, modifiers: [.command]): "cycling windows",
    ]

    /// macOS defaults that can be changed in System Settings › Keyboard › Keyboard Shortcuts.
    public static let macOSDefaults: [KeyShortcut: String] = [
        KeyShortcut(keyCode: KeyCodes.space, modifiers: [.command]): "Spotlight",
        KeyShortcut(keyCode: KeyCodes.space, modifiers: [.command, .option]): "Finder search",
        KeyShortcut(keyCode: KeyCodes.space, modifiers: [.control]): "switching input sources",
        KeyShortcut(keyCode: KeyCodes.space, modifiers: [.control, .option]): "switching input sources",
        KeyShortcut(keyCode: KeyCodes.space, modifiers: [.control, .command]): "the Character Viewer",
        KeyShortcut(keyCode: 0x14, modifiers: [.command, .shift]): "screenshots",
        KeyShortcut(keyCode: 0x15, modifiers: [.command, .shift]): "screenshots",
        KeyShortcut(keyCode: 0x17, modifiers: [.command, .shift]): "screenshots",
        KeyShortcut(keyCode: 0x14, modifiers: [.command, .shift, .control]): "screenshots",
        KeyShortcut(keyCode: 0x15, modifiers: [.command, .shift, .control]): "screenshots",
        KeyShortcut(keyCode: KeyCodes.q, modifiers: [.command, .control]): "Lock Screen",
        KeyShortcut(keyCode: KeyCodes.d, modifiers: [.command, .option]): "showing the Dock",
        KeyShortcut(keyCode: KeyCodes.n, modifiers: [.command, .control]): "the Notification Center",
    ]

    /// Shortcuts ClipboardPop uses inside its own panel.
    static let appShortcuts: [KeyShortcut: String] = [
        KeyShortcut(keyCode: KeyCodes.comma, modifiers: [.command]): "Settings",
        KeyShortcut(keyCode: KeyCodes.f, modifiers: [.command]): "Search",
    ]

    /// - Parameter systemShortcuts: enabled shortcuts read from the user's macOS keyboard settings.
    public static func validate(_ shortcut: KeyShortcut, systemShortcuts: [KeyShortcut: String] = [:]) -> Problem? {
        let m = shortcut.modifiers
        let isFunctionKey = KeyCodes.functionKeys.contains(shortcut.keyCode)
        if !isFunctionKey && m.intersection([.command, .option, .control]).isEmpty {
            return .needsModifier
        }
        if let name = reserved[shortcut] { return .reservedBySystem(name) }
        if let name = appShortcuts[shortcut] { return .usedByClipboardPop(name) }
        if let name = systemShortcuts[shortcut] ?? macOSDefaults[shortcut] { return .conflictsWithMacOSShortcut(name) }
        return nil
    }
}
