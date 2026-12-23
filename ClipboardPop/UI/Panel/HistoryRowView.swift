import AppKit
import ClipboardPopCore
import SwiftUI

/// One history item. Compact for short text, up to three lines for longer text; URLs, images
/// and files get their own layouts. Selection is shown with a tinted fill *and* a leading bar,
/// so it never relies on colour alone.
struct HistoryRowView: View {
    let summary: ClipSummary
    /// 1–9 for the ⌘1–⌘9 items, otherwise nil.
    let shortcutNumber: Int?
    let isSelected: Bool
    /// The panel's reference time for "5 min ago" labels.
    let now: Date
    let model: AppModel
    let viewModel: PanelViewModel

    @Environment(\.colorSchemeContrast) private var contrast
    /// Hover lives in the row so pointer movement re-renders only the two rows involved.
    @State private var isHovered = false
    @State private var thumbnail: NSImage?
    @State private var fileIcon: NSImage?
    @State private var firstFileMissing = false

    private var metadata: ClipMetadata { summary.metadata }
    private var highContrast: Bool { contrast == .increased || AccessibilityOverrides.increaseContrast }

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.rowGap) {
            leading
                .frame(width: DS.Size.rowLeading)
            VStack(alignment: .leading, spacing: 2) {
                content
                metaLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.leading, DS.Space.rowPaddingH)
        .padding(.trailing, DS.Space.rowPaddingH - 2)
        .padding(.vertical, DS.Space.rowPaddingV)
        .background { background }
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        .onHover { isHovered = $0 }
        .onChange(of: now) { isHovered = false } // a fresh open never starts with a stale hover
        .onTapGesture(count: 2) { viewModel.activate(summary.id) }
        .simultaneousGesture(TapGesture().onEnded { viewModel.selectedID = summary.id })
        .contextMenu { RowActions(summary: summary, model: model, viewModel: viewModel) }
        .task(id: summary.id) {
            // Only image and file rows have anything to load.
            guard metadata.kind == .image || metadata.kind == .files else { return }
            await loadVisuals()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { viewModel.activate(summary.id) }
        .accessibilityAction(named: summary.isPinned ? "Unpin" : "Pin") { Task { await model.history.togglePinned(summary.id) } }
        .accessibilityAction(named: "Copy as Plain Text") { viewModel.activate(summary.id, .plainText) }
        .accessibilityAction(named: "Preview") { viewModel.selectedID = summary.id; viewModel.previewID = summary.id }
        .accessibilityAction(named: "Delete") { viewModel.deleteWithSelectionRepair(summary.id) }
    }

    // MARK: Pieces

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
        if isSelected {
            shape.fill(Color.accentColor.opacity(highContrast ? 0.30 : 0.17))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 10).padding(.leading, 2)
                }
                .overlay {
                    if highContrast { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) }
                }
        } else if isHovered {
            shape.fill(Color.primary.opacity(0.055))
        } else {
            Color.clear
        }
    }

    @ViewBuilder private var leading: some View {
        switch metadata.kind {
        case .image:
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.primary.opacity(0.06)
                        .overlay { Image(systemName: "photo").foregroundStyle(.tertiary) }
                }
            }
            .frame(width: DS.Size.imageThumb, height: DS.Size.imageThumb)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.tile, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
        case .files:
            if let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .frame(width: DS.Size.fileIcon, height: DS.Size.fileIcon)
                    .opacity(firstFileMissing ? 0.45 : 1)
            } else {
                SymbolTile(systemName: "doc", tint: .gray)
            }
        case .link:
            SymbolTile(systemName: "link", tint: .blue)
        case .richText:
            SymbolTile(systemName: "textformat", tint: .purple)
        case .text:
            SymbolTile(systemName: metadata.isCodeLike ? "chevron.left.forwardslash.chevron.right" : "text.alignleft", tint: metadata.isCodeLike ? .teal : .accentColor)
        }
    }

    @ViewBuilder private var content: some View {
        switch metadata.kind {
        case .link:
            Text(metadata.title ?? "Link")
                .font(DS.Font.rowTitle)
                .lineLimit(1)
            Text(verbatim: metadata.linkURL ?? metadata.previewText)
                .font(DS.Font.meta)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        case .image:
            Text(imageTitle)
                .font(DS.Font.rowTitle)
                .lineLimit(1)
        case .files:
            Text(fileTitle)
                .font(DS.Font.rowTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            if metadata.fileCount > 1 {
                Text(verbatim: metadata.fileNames.dropFirst().prefix(4).joined(separator: ", "))
                    .font(DS.Font.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        case .text, .richText:
            Text(verbatim: metadata.previewText.isEmpty ? " " : metadata.previewText)
                .font(metadata.isCodeLike ? DS.Font.code : DS.Font.rowBody)
                .lineLimit(metadata.characterCount > 80 || metadata.lineCount > 1 ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    private var imageTitle: String {
        if let w = metadata.imagePixelWidth, let h = metadata.imagePixelHeight { return "Image · \(w) × \(h)" }
        return "Image"
    }

    private var fileTitle: String {
        metadata.fileCount > 1 ? "\(metadata.fileCount) items · \(metadata.fileNames.first ?? "")" : (metadata.fileNames.first ?? "File")
    }

    private var metaLine: some View {
        HStack(spacing: 5) {
            if summary.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Text(metaText)
                .lineLimit(1)
            if metadata.kind == .files && firstFileMissing {
                Label("Original unavailable", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
        }
        .font(DS.Font.meta)
        .foregroundStyle(.secondary)
    }

    private var metaText: String {
        var parts: [String] = []
        if let source = metadata.source.displayName { parts.append(source) }
        parts.append(Formatting.age(of: summary.lastUsedAt, now: now))
        switch metadata.kind {
        case .image:
            if let label = metadata.imageTypeLabel { parts.append(label) }
            parts.append(Formatting.bytes(summary.payloadByteCount))
        case .richText:
            parts.append("Formatted")
        case .text where metadata.lineCount > 3:
            parts.append("\(metadata.lineCount) lines")
        default:
            break
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var trailing: some View {
        if isHovered || isSelected {
            HStack(spacing: 2) {
                Button {
                    Task { await model.history.togglePinned(summary.id) }
                } label: {
                    Image(systemName: summary.isPinned ? "pin.slash" : "pin")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .help(summary.isPinned ? "Unpin (⌘P)" : "Pin (⌘P)")
                .accessibilityLabel(summary.isPinned ? "Unpin" : "Pin")

                Menu {
                    RowActions(summary: summary, model: model, viewModel: viewModel)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 20, height: 20)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More actions")
            }
            .foregroundStyle(.secondary)
            .transition(.opacity)
        } else if let shortcutNumber {
            Text("⌘\(shortcutNumber)")
                .font(DS.Font.meta.monospacedDigit())
                .foregroundStyle(.tertiary)
                .padding(.top, 1)
                .padding(.trailing, 4)
                .accessibilityHidden(true)
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = []
        switch metadata.kind {
        case .text: parts.append("Text: \(metadata.previewText.prefix(160))")
        case .richText: parts.append("Formatted text: \(metadata.previewText.prefix(160))")
        case .link: parts.append("Link to \(metadata.title ?? "website")")
        case .image: parts.append(imageTitle)
        case .files: parts.append(metadata.fileCount > 1 ? "\(metadata.fileCount) files" : "File \(metadata.fileNames.first ?? "")")
        }
        if let source = metadata.source.displayName { parts.append("from \(source)") }
        parts.append(Formatting.age(of: summary.lastUsedAt, now: now))
        if summary.isPinned { parts.append("pinned") }
        if let shortcutNumber { parts.append("Command \(shortcutNumber)") }
        return parts.joined(separator: ", ")
    }

    private func loadVisuals() async {
        if metadata.kind == .image, summary.hasThumbnail {
            thumbnail = model.thumbnails.cachedImage(for: summary.id)
            if thumbnail == nil { thumbnail = await model.thumbnails.thumbnail(for: summary.id) }
        }
        if metadata.kind == .files, let first = metadata.filePaths.first {
            let exists = await model.thumbnails.fileExists(first)
            firstFileMissing = !exists
            fileIcon = model.thumbnails.icon(forPath: first)
        }
    }
}

/// Actions shared by the context menu and the row's overflow menu.
struct RowActions: View {
    let summary: ClipSummary
    let model: AppModel
    let viewModel: PanelViewModel

    var body: some View {
        let textual = summary.kind.isTextual
        Button("Copy") { Task { await model.perform(.copy, on: summary.id) } }
        if model.settings.defaultAction == .paste || model.permissions.directPasteAvailable {
            Button("Paste") { Task { await model.perform(.paste, on: summary.id) } }
        }
        if textual {
            Button("Copy as Plain Text") { Task { await model.perform(.copyPlainText, on: summary.id) } }
        }
        if summary.kind == .files {
            Button("Copy Path") { Task { await model.perform(.copyPaths, on: summary.id) } }
        }
        Divider()
        Button(summary.isPinned ? "Unpin" : "Pin") { Task { await model.history.togglePinned(summary.id) } }
        Button("Preview") {
            viewModel.selectedID = summary.id
            viewModel.previewID = summary.id
        }
        Divider()
        Button("Delete", role: .destructive) { viewModel.deleteWithSelectionRepair(summary.id) }
    }
}
