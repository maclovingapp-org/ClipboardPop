import AppKit
import ClipboardPopCore
import SwiftUI

/// A borderless AppKit search field so focus and input-method behaviour are fully native.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusRequest: Int

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13, weight: .regular)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel("Search clipboard history")
        field.setAccessibilityHelp("Type to filter. Use the up and down arrows to choose an item and Return to use it.")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != text, field.currentEditor() == nil || text.isEmpty {
            field.stringValue = text
        }
        field.placeholderString = placeholder
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var lastFocusRequest = -1

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

struct SearchBar: View {
    @Bindable var viewModel: PanelViewModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SearchField(text: $viewModel.query, placeholder: "Search clipboard history", focusRequest: viewModel.focusRequest)
                .frame(height: 18)
            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                    viewModel.focusSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DS.Space.rowPaddingH + 2)
        .padding(.vertical, DS.Space.xs + 2)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.field, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        }
    }
}

extension HistoryFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .text: "Text"
        case .images: "Images"
        case .files: "Files"
        case .pinned: "Pinned"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.stack"
        case .text: "text.alignleft"
        case .images: "photo"
        case .files: "doc"
        case .pinned: "pin"
        }
    }
}

/// Filter chips. The selected chip carries a Liquid Glass lens that morphs between positions.
struct FilterBar: View {
    @Bindable var viewModel: PanelViewModel
    var pinnedCount: Int
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(HistoryFilter.allCases, id: \.self) { filter in
                    chip(filter)
                }
                Spacer(minLength: 0)
            }
        }
        // Only the selection lens animates; the list below swaps instantly.
        .animation(DS.motion(reduceMotion), value: viewModel.filter)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter")
    }

    @ViewBuilder
    private func chip(_ filter: HistoryFilter) -> some View {
        let selected = viewModel.filter == filter
        Button {
            viewModel.filter = filter
        } label: {
            HStack(spacing: 4) {
                Text(filter.title)
                if filter == .pinned, pinnedCount > 0 {
                    Text("\(pinnedCount)")
                        .foregroundStyle(selected ? Color.primary.opacity(0.7) : Color.secondary.opacity(0.8))
                        .monospacedDigit()
                }
            }
            .font(DS.Font.chip.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(SelectedGlass(selected: selected, namespace: glassNamespace))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Shows \(filter.title.lowercased()) items")
    }
}

private struct SelectedGlass: ViewModifier {
    var selected: Bool
    var namespace: Namespace.ID

    func body(content: Content) -> some View {
        if selected {
            content
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.22)).interactive(), in: .capsule)
                .glassEffectID("selected-filter", in: namespace)
        } else {
            content
        }
    }
}
