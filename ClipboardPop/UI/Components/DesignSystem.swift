import AppKit
import SwiftUI

/// Shared visual language. Every surface draws from these tokens instead of local numbers.
///
/// - Radii are concentric: each inner shape = outer radius − its inset.
/// - Spacing is a 4-pt scale, named by size and by purpose.
/// - Type uses semantic text styles (they follow the system's text size), never fixed points,
///   except monospaced code, which pairs with the row body size.
/// - Buttons: one `.glassProminent` primary per surface, `.glass` for secondary actions,
///   borderless icon buttons for row/inline tools. Destructive primaries add `.tint(.red)`
///   and are never the default (Return) action. Settings forms use standard bordered controls.
enum DS {
    enum Radius {
        /// Matches the corner macOS gives the panel window (measured: 16 pt), so the glass, the
        /// window's edge and its shadow share one outline.
        static let panel: CGFloat = 16
        static let surface: CGFloat = 10      // panel − 8 pt inset, rounded up a touch
        static let row: CGFloat = 7           // surface − 4 pt inset, rounded up a touch
        static let field: CGFloat = 10        // search field, same as the surface beside it
        static let tile: CGFloat = 6
        static let card: CGFloat = 14         // onboarding / about cards (not inside the panel)
    }

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32

        /// Glass shell → inner surfaces.
        static let panelInset: CGFloat = 8
        /// Inside a row: leading column ↔ text, and the row's own padding.
        static let rowGap: CGFloat = 10
        static let rowPaddingH: CGFloat = 8
        static let rowPaddingV: CGFloat = 6
        /// Between rows in the list.
        static let rowSpacing: CGFloat = 2
        /// Padding inside cards and banners.
        static let card: CGFloat = 16
    }

    enum Size {
        static let panelWidth: CGFloat = 376
        static let panelHeight: CGFloat = 488
        static let panelMinHeight: CGFloat = 300
        /// Fixed leading column in every row, so titles line up whatever the item type.
        static let rowLeading: CGFloat = 32
        static let tile: CGFloat = 24
        static let imageThumb: CGFloat = 32
        static let fileIcon: CGFloat = 28
        static let stateTile: CGFloat = 44
        static let pageTile: CGFloat = 52
        /// Shared reading width for onboarding pages.
        static let pageContentWidth: CGFloat = 460
    }

    /// Semantic type roles.
    enum Font {
        static let pageTitle: SwiftUI.Font = .largeTitle.weight(.bold)
        static let pageSubtitle: SwiftUI.Font = .title3
        static let stateTitle: SwiftUI.Font = .headline
        static let body: SwiftUI.Font = .callout
        static let rowTitle: SwiftUI.Font = .callout.weight(.medium)
        static let rowBody: SwiftUI.Font = .callout
        static let code: SwiftUI.Font = .system(.subheadline, design: .monospaced)
        /// Secondary metadata, hints and status (11 pt, not 10 pt `caption`, for legibility on glass).
        static let meta: SwiftUI.Font = .subheadline
        static let chip: SwiftUI.Font = .subheadline
    }

    /// Quick, interruptible motion; collapses to a short fade with Reduce Motion.
    static func motion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18, extraBounce: 0)
    }

    static func gentle(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.2)
    }
}

/// The readable surface that list content sits on, inside the glass shell.
struct ContentSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                    .fill(fill)
            }
            .overlay {
                if contrast == .increased || AccessibilityOverrides.increaseContrast {
                    RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
    }

    private var fill: Color {
        if reduceTransparency || AccessibilityOverrides.reduceTransparency { return Color(nsColor: .textBackgroundColor) }
        return scheme == .dark ? Color.black.opacity(0.26) : Color.white.opacity(0.72)
    }
}

/// A quiet grouped card for onboarding and About (Settings uses the system grouped form).
struct CardSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        content
            .padding(DS.Space.card)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(0.045)))
            .overlay {
                if contrast == .increased || AccessibilityOverrides.increaseContrast {
                    shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
            }
    }
}

/// Button hierarchy in one place: glass on glass/onboarding surfaces, standard bordered
/// controls inside Settings forms (which use the system grouped style).
struct ActionButtonStyle: ViewModifier {
    enum Role { case primary, secondary }
    var role: Role
    var inForm: Bool

    func body(content: Content) -> some View {
        switch (role, inForm) {
        case (.primary, false): content.buttonStyle(.glassProminent)
        case (.secondary, false): content.buttonStyle(.glass)
        case (.primary, true): content.buttonStyle(.borderedProminent)
        case (.secondary, true): content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func actionButton(_ role: ActionButtonStyle.Role, inForm: Bool = false) -> some View {
        modifier(ActionButtonStyle(role: role, inForm: inForm))
    }
    func contentSurface() -> some View { modifier(ContentSurface()) }
    func cardSurface() -> some View { modifier(CardSurface()) }
}

/// A small rounded tile holding an SF Symbol, used for row and settings icons.
struct SymbolTile: View {
    var systemName: String
    var tint: Color = .accentColor
    var size: CGFloat = DS.Size.tile

    var body: some View {
        RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
            .fill(tint.opacity(0.14))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }
}

/// Keyboard key cap used in hints and the onboarding tutorial.
struct KeyCap: View {
    var label: String
    var highlighted = false
    var large = false

    var body: some View {
        let side: CGFloat = large ? 52 : 26
        Text(label)
            .font(.system(size: large ? 24 : 13, weight: .semibold, design: .rounded))
            .frame(minWidth: side, minHeight: side)
            .padding(.horizontal, label.count > 1 ? (large ? 12 : 8) : 4)
            .background {
                RoundedRectangle(cornerRadius: large ? 12 : 7, style: .continuous)
                    .fill(highlighted ? Color.accentColor.opacity(0.9) : Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.18), radius: 0, x: 0, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: large ? 12 : 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }
            .foregroundStyle(highlighted ? Color.white : Color.primary)
    }
}

/// A short, honest status pill (e.g. "Allowed", "Not enabled").
struct StatusPill: View {
    enum Tone { case good, neutral, attention }
    var text: String
    var tone: Tone

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: icon)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch tone {
        case .good: "checkmark.circle.fill"
        case .neutral: "circle.dashed"
        case .attention: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch tone {
        case .good: .green
        case .neutral: .secondary
        case .attention: .orange
        }
    }
}
