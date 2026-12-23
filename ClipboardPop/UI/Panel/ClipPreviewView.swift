import AppKit
import ClipboardPopCore
import SwiftUI

/// Full, inert preview of one item. Text and RTF are shown in a native non-editable text view
/// with link attributes removed; HTML is never rendered (its plain text is shown instead); links
/// are never fetched; files are listed, not opened.
struct ClipPreviewView: View {
    let summary: ClipSummary
    let model: AppModel
    let viewModel: PanelViewModel

    /// Built once per item in `load()`, off the main actor — never in `body`.
    @State private var text: NSAttributedString?
    @State private var image: NSImage?
    @State private var loaded = false
    @State private var loadFailed = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            Group {
                if loadFailed {
                    ContentUnavailableView("Can't show this item", systemImage: "exclamationmark.triangle", description: Text("Its stored data couldn't be decrypted."))
                } else if loaded {
                    content
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.5)
            footer
        }
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
        .task(id: summary.id) { await load() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview")
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DS.Font.stateTitle).lineLimit(1)
                Text(subtitle).font(DS.Font.meta).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                viewModel.previewID = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Close preview")
        }
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.s + 2)
        .padding(.vertical, DS.Space.s + 2)
    }

    private var footer: some View {
        HStack {
            Button(summary.isPinned ? "Unpin" : "Pin") {
                Task { await model.history.togglePinned(summary.id) }
            }
            .buttonStyle(.glass)
            Spacer()
            if summary.kind.isTextual {
                Button("Copy Plain Text") { viewModel.activate(summary.id, .plainText) }
                    .buttonStyle(.glass)
            }
            Button(model.settings.defaultAction == .paste ? "Paste" : "Copy") { viewModel.activate(summary.id) }
                .buttonStyle(.glassProminent)
        }
        .controlSize(.regular)
        .padding(.horizontal, DS.Space.m)
        .padding(.vertical, DS.Space.s + 2)
    }

    private var title: String {
        switch summary.kind {
        case .text: summary.metadata.isCodeLike ? "Code" : "Text"
        case .richText: "Formatted Text"
        case .link: summary.metadata.title ?? "Link"
        case .image: "Image"
        case .files: summary.metadata.fileCount == 1 ? "File" : "\(summary.metadata.fileCount) Files"
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let source = summary.metadata.source.displayName { parts.append(source) }
        parts.append(summary.lastUsedAt.formatted(date: .abbreviated, time: .shortened))
        switch summary.kind {
        case .text, .richText, .link:
            parts.append("\(summary.metadata.characterCount.formatted()) characters")
        case .image:
            if let w = summary.metadata.imagePixelWidth, let h = summary.metadata.imagePixelHeight { parts.append("\(w) × \(h)") }
            parts.append(Formatting.bytes(summary.payloadByteCount))
        case .files:
            break
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var content: some View {
        switch summary.kind {
        case .text, .link, .richText:
            InertTextView(attributed: text ?? NSAttributedString(string: summary.metadata.previewText), contentID: summary.id)
        case .image:
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(DS.Space.m)
                    .accessibilityLabel(subtitle)
            } else {
                ProgressView()
            }
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    ForEach(summary.metadata.filePaths, id: \.self) { path in
                        FilePreviewRow(path: path, cache: model.thumbnails)
                    }
                    if summary.metadata.fileCount > summary.metadata.filePaths.count {
                        Text("and \(summary.metadata.fileCount - summary.metadata.filePaths.count) more")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("ClipboardPop saves references to files, not copies. If a file is moved or deleted, pasting this item can't bring it back.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, DS.Space.s)
                }
                .padding(DS.Space.m)
            }
        }
    }

    /// Preview text is capped so a multi-megabyte copy can't stall layout; the full item is still pasted.
    nonisolated static let previewCharacterLimit = 200_000

    /// Builds the preview text off the main actor.
    @concurrent nonisolated static func makeText(_ payload: ClipPayload, kind: ClipKind, isCode: Bool, fallback: String) async -> NSAttributedString {
        let font = isCode ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 13)
        if kind == .richText, let rich = inertRichText(payload) {
            if rich.length > previewCharacterLimit {
                return rich.attributedSubstring(from: NSRange(location: 0, length: previewCharacterLimit))
            }
            return rich
        }
        var string = (kind == .richText ? payload.joinedPlainText : payload.plainText) ?? fallback
        if string.utf16.count > previewCharacterLimit {
            string = String(string.prefix(previewCharacterLimit)) + "\n\n… (preview shortened; the full text is copied or pasted)"
        }
        return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
    }

    @concurrent nonisolated static func decodeImage(_ data: Data) async -> CGImage? {
        ImageProcessing.downsample(data, maxPixelSize: 1200)
    }

    /// RTF/RTFD only (never HTML). Links are stripped so nothing in a preview can be opened by accident.
    nonisolated static func inertRichText(_ payload: ClipPayload) -> NSAttributedString? {
        for item in payload.items {
            for (type, docType) in [(PasteboardTypes.rtfd, NSAttributedString.DocumentType.rtfd), (PasteboardTypes.rtf, .rtf)] {
                guard let data = item.data(for: type),
                      let parsed = try? NSMutableAttributedString(data: data, options: [.documentType: docType], documentAttributes: nil) else { continue }
                parsed.removeAttribute(.link, range: NSRange(location: 0, length: parsed.length))
                return parsed
            }
        }
        return nil
    }

    /// Runs per item (`.task(id:)`), so moving to another item cancels the previous load and
    /// nothing from it is ever shown for the new item.
    private func load() async {
        text = nil
        image = nil
        loaded = false
        loadFailed = false
        guard let payload = await model.history.payload(for: summary.id) else {
            if !Task.isCancelled { loadFailed = true }
            return
        }
        guard !Task.isCancelled else { return }
        switch summary.kind {
        case .text, .link, .richText:
            let built = await Self.makeText(payload, kind: summary.kind, isCode: summary.metadata.isCodeLike, fallback: summary.metadata.previewText)
            guard !Task.isCancelled else { return }
            text = built
        case .image:
            // Decoded only on explicit preview, at panel size, off the main actor.
            if let data = payload.items.first?.representations.first(where: { PasteboardTypes.isImageType($0.type) })?.data,
               let cgImage = await Self.decodeImage(data) {
                guard !Task.isCancelled else { return }
                image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        case .files:
            break
        }
        loaded = true
    }
}

private struct FilePreviewRow: View {
    let path: String
    let cache: ThumbnailCache
    @State private var exists: Bool?

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(nsImage: cache.icon(forPath: path))
                .resizable()
                .frame(width: 28, height: 28)
                .opacity(exists == false ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if exists == false {
                    Text("Original unavailable — it was moved or deleted.").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .task { exists = await cache.fileExists(path) }
        .accessibilityElement(children: .combine)
    }
}

/// A read-only, selectable AppKit text view. No editing, no link activation, no web content.
struct InertTextView: NSViewRepresentable {
    let attributed: NSAttributedString
    /// Text is replaced only when this changes (not compared character by character on every update).
    let contentID: UUID

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = true
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 10, height: 10)
            text.isAutomaticLinkDetectionEnabled = false
            text.isAutomaticDataDetectionEnabled = false
            text.setAccessibilityLabel("Preview text")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        if context.coordinator.shown !== attributed || context.coordinator.contentID != contentID {
            context.coordinator.shown = attributed
            context.coordinator.contentID = contentID
            text.textStorage?.setAttributedString(attributed)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: NSAttributedString?
        var contentID: UUID?
    }
}
