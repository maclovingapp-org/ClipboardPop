import Foundation

/// Why a Direct Paste request turned into a plain copy. Each case has a short, honest explanation.
public enum DirectPasteFallback: Sendable, Equatable {
    case notEnabled
    case permissionMissing
    case noTarget
    case targetQuit
    case targetIsClipboardPop
    case secureInput
    case activationFailed
    case unsupportedContent

    public var message: String {
        switch self {
        case .notEnabled: "Copied. Press ⌘V to paste."
        case .permissionMissing: "Copied. Direct Paste needs Accessibility access — press ⌘V to paste."
        case .noTarget: "Copied. No app to paste into — press ⌘V where you need it."
        case .targetQuit: "Copied. The app you were using has quit."
        case .targetIsClipboardPop: "Copied. Press ⌘V to paste."
        case .secureInput: "Copied. A secure text field is active, so ClipboardPop didn't send ⌘V."
        case .activationFailed: "Copied. Couldn't return to the previous app — press ⌘V to paste."
        case .unsupportedContent: "Copied. Press ⌘V to paste."
        }
    }
}

public enum DirectPasteDecision: Sendable, Equatable {
    case paste
    case copyOnly(DirectPasteFallback)
}

/// The facts the direct-paste service gathers just before acting.
public struct DirectPasteConditions: Sendable, Equatable {
    public var requested: Bool
    public var permissionGranted: Bool
    public var hasTarget: Bool
    public var targetIsRunning: Bool
    public var targetIsClipboardPop: Bool
    public var secureInputActive: Bool

    public init(requested: Bool, permissionGranted: Bool, hasTarget: Bool, targetIsRunning: Bool, targetIsClipboardPop: Bool, secureInputActive: Bool) {
        self.requested = requested
        self.permissionGranted = permissionGranted
        self.hasTarget = hasTarget
        self.targetIsRunning = targetIsRunning
        self.targetIsClipboardPop = targetIsClipboardPop
        self.secureInputActive = secureInputActive
    }
}

/// Pure decision logic so every fallback path is unit tested. The pasteboard is always written
/// first; the paste keystroke is only sent when every condition holds.
public enum DirectPastePlanner {
    public static func decide(_ c: DirectPasteConditions) -> DirectPasteDecision {
        guard c.requested else { return .copyOnly(.notEnabled) }
        guard c.permissionGranted else { return .copyOnly(.permissionMissing) }
        guard c.hasTarget else { return .copyOnly(.noTarget) }
        guard !c.targetIsClipboardPop else { return .copyOnly(.targetIsClipboardPop) }
        guard c.targetIsRunning else { return .copyOnly(.targetQuit) }
        guard !c.secureInputActive else { return .copyOnly(.secureInput) }
        return .paste
    }
}
