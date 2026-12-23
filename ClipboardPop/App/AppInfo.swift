import AppKit
import OSLog

/// Unified logging. Clipboard payloads, search strings, file paths and source names are never logged;
/// only counts, durations, states and enum-like reasons, all marked public deliberately.
nonisolated enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "com.macloving.clipboardpop"
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let storage = Logger(subsystem: subsystem, category: "storage")
    static let panel = Logger(subsystem: subsystem, category: "panel")
    static let paste = Logger(subsystem: subsystem, category: "paste")
    static let app = Logger(subsystem: subsystem, category: "app")
}

/// Facts about this build and where it keeps data.
nonisolated enum AppInfo {
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.macloving.clipboardpop" }
    static var name: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "ClipboardPop" }
    static var version: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "?" }
    static var signingKind: String { (Bundle.main.object(forInfoDictionaryKey: "CPSigningKind") as? String) ?? "adhoc" }
    static var dataFolderName: String { (Bundle.main.object(forInfoDictionaryKey: "CPDataFolderName") as? String) ?? "com.macloving.clipboardpop" }

    /// ~/Library/Application Support/com.macloving.clipboardpop (or …clipboardpop.debug for development builds).
    static var dataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: dataFolderName, directoryHint: .isDirectory)
    }

    /// Keychain service for the history encryption key, distinct per build identity.
    static var keychainService: String { "\(bundleID).history-key" }

    static var bundlePath: String { Bundle.main.bundlePath }

    /// macOS runs quarantined downloads from a randomized read-only location; permissions granted there do not stick.
    static var isTranslocated: Bool { bundlePath.contains("/AppTranslocation/") }

    static var stableInstallPath: String { "/Applications/ClipboardPop.app" }
}
