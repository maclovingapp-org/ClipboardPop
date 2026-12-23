import ClipboardPopCore
import Observation
import SwiftUI

@Observable
final class OnboardingState {
    var page: OnboardingPage = .welcome {
        didSet { isTutorialActive = page == .ready }
    }
    var isTutorialActive = false
}

struct OnboardingView: View {
    let model: AppModel
    @Bindable var state: OnboardingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch state.page {
                case .welcome: WelcomePage()
                case .privacy: PrivacyPage(model: model)
                case .directPaste: DirectPastePage(model: model)
                case .ready: ReadyPage(model: model, state: state)
                }
            }
            .id(state.page)
            // Out, then in: the old page fades before the new one appears, so two layouts of
            // text are never drawn over each other (sliding/crossfading pages did that).
            .transition(.asymmetric(
                insertion: .opacity.animation(.easeOut(duration: reduceMotion ? 0.1 : 0.14).delay(0.08)),
                removal: .opacity.animation(.easeIn(duration: 0.08))
            ))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, DS.Space.xxl + DS.Space.s)

            navigation
                .padding(.horizontal, DS.Space.xl + DS.Space.xs)
                .padding(.bottom, DS.Space.xl)
                .padding(.top, DS.Space.m)
        }
        .frame(width: 620, height: 600)
        .background(OnboardingBackdrop())
        // Drives the step dots; the page transition carries its own timing.
        .animation(DS.gentle(reduceMotion), value: state.page)
    }

    /// Back on the left, the page's actions on the right, the step dots centred on the window
    /// (as an overlay, so uneven button widths never push them off centre).
    private var navigation: some View {
        HStack(spacing: DS.Space.m) {
            if state.page != .welcome {
                Button("Back") { previous() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
            }
            Spacer()
            switch state.page {
            case .welcome:
                Button("Get Started") { next() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            case .privacy:
                if model.settings.captureConsentGiven {
                    Button("Continue") { next() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not Now") { next() }
                        .buttonStyle(.glass)
                    Button("Turn On History") {
                        model.giveCaptureConsent()
                        next()
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                }
            case .directPaste:
                if model.permissions.accessibility == .granted {
                    Button("Continue") { next() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue with Copy Only") {
                        model.settings.defaultAction = .copy
                        next()
                    }
                    .buttonStyle(.glass)
                }
            case .ready:
                Button("Done") { model.windows.closeOnboarding() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .overlay {
            HStack(spacing: 7) {
                ForEach(OnboardingPage.allCases, id: \.self) { page in
                    Capsule()
                        .fill(page == state.page ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: page == state.page ? 18 : 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(state.page.rawValue + 1) of \(OnboardingPage.allCases.count)")
            .allowsHitTesting(false)
        }
    }

    private func next() {
        if let next = OnboardingPage(rawValue: state.page.rawValue + 1) { state.page = next }
    }

    private func previous() {
        if let prev = OnboardingPage(rawValue: state.page.rawValue - 1) { state.page = prev }
    }
}

/// A calm, tinted backdrop that keeps text on a readable surface.
private struct OnboardingBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [Color.accentColor.opacity(scheme == .dark ? 0.18 : 0.10), .clear], startPoint: .top, endPoint: .center)
        }
        .ignoresSafeArea()
    }
}

/// Every page shares one layout: a header, then a body in a single reading column, the whole
/// group centred vertically so short and long pages are equally balanced.
private struct OnboardingPageLayout<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: DS.Space.xl + DS.Space.xs) {
            header
            content
                .frame(maxWidth: DS.Size.pageContentWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PageHeader<Visual: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var visual: Visual

    var body: some View {
        VStack(spacing: DS.Space.m) {
            visual
            VStack(spacing: DS.Space.s) {
                Text(title)
                    .font(DS.Font.pageTitle)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(DS.Font.pageSubtitle)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: DS.Size.pageContentWidth)
        }
    }
}

extension PageHeader where Visual == SymbolTile {
    init(symbol: String, title: String, subtitle: String) {
        self.init(title: title, subtitle: subtitle) { SymbolTile(systemName: symbol, size: DS.Size.pageTile) }
    }
}

private struct FeatureRow: View {
    var symbol: String
    var title: String
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.m + 2) {
            SymbolTile(systemName: symbol, size: 34)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(title).font(.headline)
                Text(text).font(DS.Font.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Pages

private struct WelcomePage: View {
    var body: some View {
        OnboardingPageLayout {
            PageHeader(title: "Welcome to ClipboardPop", subtitle: "Everything you copy, one shortcut away.") {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 104, height: 104)
                    .accessibilityHidden(true)
            }
        } content: {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                FeatureRow(symbol: "magnifyingglass", title: "Find what you copied", text: "Search recent text, links, images and files, then reuse them with Return.")
                FeatureRow(symbol: "pin", title: "Pin what you reuse", text: "Pinned items stay put when history is cleared or expires.")
                FeatureRow(symbol: "lock", title: "Private by design", text: "Encrypted on this Mac. No accounts, no cloud, no tracking.")
            }
            .padding(.horizontal, DS.Space.l)
        }
    }
}

private struct PrivacyPage: View {
    let model: AppModel
    @State private var showDetails = false

    var body: some View {
        OnboardingPageLayout {
            PageHeader(symbol: "lock.shield", title: "Your history stays on this Mac", subtitle: model.settings.captureConsentGiven ? "History is on. You can turn it off anytime in Settings." : "Turn on history to start saving what you copy.")
        } content: {
            VStack(spacing: DS.Space.l) {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    FeatureRow(symbol: "lock.doc", title: "Encrypted on disk", text: "Saved items are encrypted with a key kept in your keychain.")
                    FeatureRow(symbol: "eye.slash", title: "Secrets are skipped", text: "Copies from password managers, and items that apps mark as confidential, aren't saved.")
                    FeatureRow(symbol: "pause.circle", title: "You're in control", text: "Pause anytime, exclude apps, and delete single items or everything.")
                }
                .padding(.horizontal, DS.Space.l)

                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ClipboardAccessStatusView(model: model)
                    DisclosureGroup("Details", isExpanded: $showDetails) {
                        Text("Only things you copy after you turn history on are saved — what's on your clipboard right now isn't. ClipboardPop keeps up to 200 unpinned items for 30 days by default (adjustable). It stores references to copied files, not the files themselves. Skipping secrets is best effort: apps that don't mark sensitive copies can't always be recognised, so pause saving before copying something you'd rather not keep.")
                            .font(DS.Font.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, DS.Space.xs)
                    }
                    .font(DS.Font.body)
                }
                .cardSurface()
            }
        }
    }
}

private struct DirectPastePage: View {
    let model: AppModel

    var body: some View {
        OnboardingPageLayout {
            PageHeader(title: "Direct Paste is optional", subtitle: "Choose an item and it's pasted straight into the app you were using.") {
                DirectPasteIllustration()
                    .frame(height: 100)
            }
        } content: {
            DirectPasteSetupView(model: model, onboarding: true)
                .cardSurface()
        }
        .onAppear { model.permissions.refresh() }
    }
}

private struct ReadyPage: View {
    let model: AppModel
    @Bindable var state: OnboardingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pressed: Bool { model.shortcutPressCount > 0 }

    var body: some View {
        OnboardingPageLayout {
            PageHeader(symbol: pressed ? "checkmark" : "keyboard", title: pressed ? "That's it!" : "Try your shortcut", subtitle: pressed ? "Press it again (or Escape) to close the panel. It opens the same way from any app." : "Press it now to open ClipboardPop.")
        } content: {
            VStack(spacing: DS.Space.l) {
                if let shortcut = model.settings.shortcut, case .registered = model.hotKey.state {
                    HStack(spacing: DS.Space.s) {
                        ForEach(Array(keyCaps(for: shortcut).enumerated()), id: \.offset) { _, cap in
                            KeyCap(label: cap, highlighted: pressed, large: true)
                                .scaleEffect(pressed && !reduceMotion ? 1.06 : 1)
                        }
                    }
                    .animation(DS.motion(reduceMotion), value: pressed)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(HotKeyService.accessibilityLabel(shortcut))
                } else {
                    VStack(spacing: DS.Space.s) {
                        ShortcutStatusView(model: model)
                        Text("You can always open ClipboardPop from the clipboard icon in the menu bar.")
                            .font(DS.Font.body).foregroundStyle(.secondary)
                    }
                }
                Button("Change Shortcut…") { model.windows.showSettings(tab: .shortcuts) }
                    .buttonStyle(.link)

                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Toggle("Open ClipboardPop at login", isOn: Binding(
                        get: { model.loginItem.status == .enabled || model.loginItem.status == .requiresApproval },
                        set: { model.loginItem.setEnabled($0) }
                    ))
                    if model.loginItem.status == .requiresApproval {
                        Text("Approve ClipboardPop in System Settings › General › Login Items.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("You can reopen this guide from Settings › Help, and review permissions in Settings › Permissions.")
                        .font(DS.Font.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .cardSurface()
                .padding(.top, DS.Space.s)
            }
        }
        .onAppear {
            state.isTutorialActive = true
            model.shortcutPressCount = 0
            model.loginItem.refresh()
        }
    }

    private func keyCaps(for shortcut: KeyShortcut) -> [String] {
        shortcut.modifiers.symbols.map(String.init) + [HotKeyService.keyName(for: shortcut.keyCode)]
    }
}

/// "Select a history item → it's pasted into your current app."
struct DirectPasteIllustration: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pasted = false

    var body: some View {
        HStack(spacing: 18) {
            // Mini history panel
            VStack(alignment: .leading, spacing: 5) {
                miniRow(width: 70, selected: false)
                miniRow(width: 92, selected: true)
                miniRow(width: 58, selected: false)
            }
            .padding(10)
            .frame(width: 140, height: 96)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))

            Image(systemName: "arrow.right")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            // Mini document window
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 7, height: 7) }
                }
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.35)).frame(width: 110, height: 6)
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(width: pasted ? 92 : 0, height: 6)
                    Rectangle().fill(Color.primary).frame(width: 1.5, height: 12)
                }
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.25)).frame(width: 80, height: 6)
            }
            .padding(10)
            .frame(width: 150, height: 96, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Illustration: choosing an item in ClipboardPop pastes it into the app you were using.")
        .onAppear {
            if reduceMotion {
                pasted = true
            } else {
                withAnimation(.easeOut(duration: 0.6).delay(0.4)) { pasted = true }
            }
        }
    }

    private func miniRow(width: CGFloat, selected: Bool) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(selected ? 0.9 : 0.35)).frame(width: 12, height: 12)
            RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(selected ? 0.55 : 0.25)).frame(width: width, height: 6)
        }
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.2) : .clear))
    }
}
