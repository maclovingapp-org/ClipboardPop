import Foundation

/// Cheap, bounded text helpers used while processing a capture. All work is capped by length.
public enum TextAnalysis {
    public static let previewCharacterLimit = 600
    public static let previewLineLimit = 8
    public static let searchCharacterLimit = 4000

    /// A display preview that keeps line breaks but drops leading blank lines and normalises tabs.
    public static func preview(of text: String) -> String {
        let head = text.prefix(previewCharacterLimit * 2)
        var lines: [Substring] = []
        for line in head.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if lines.isEmpty && line.allSatisfy(\.isWhitespace) { continue }
            lines.append(line)
            if lines.count == previewLineLimit { break }
        }
        var joined = lines.joined(separator: "\n").replacingOccurrences(of: "\t", with: "    ")
        while joined.last?.isWhitespace == true { joined.removeLast() }
        if joined.count > previewCharacterLimit { joined = String(joined.prefix(previewCharacterLimit)) }
        return joined
    }

    /// Whether text is a single web link (no surrounding prose).
    public static func singleLink(in text: String) -> URL? {
        guard text.utf8.count <= 4200 else { return nil } // cheap check before trimming long text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 4096, !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = url.host(), host.contains(".") || host == "localhost" else { return nil }
            return url
        case "mailto", "ftp", "sftp", "ssh":
            return url
        default:
            return nil
        }
    }

    /// The host shown as a link's title, without a leading "www.".
    public static func displayHost(of url: URL) -> String? {
        if url.scheme?.lowercased() == "mailto" {
            return String(url.absoluteString.dropFirst("mailto:".count).prefix(80))
        }
        guard var host = url.host(percentEncoded: false) else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// A rough "this looks like source code" signal used to pick a monospaced preview font.
    public static func looksLikeCode(_ text: String) -> Bool {
        let sample = text.prefix(1500)
        let lines = sample.split(whereSeparator: \.isNewline)
        let first = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let starters = ["#!", "#include", "import ", "package ", "func ", "def ", "class ", "<?", "const ", "let ", "var ", "SELECT ", "{", "//", "/*", "$ "]
        if starters.contains(where: { first.hasPrefix($0) }) && (lines.count > 1 || first.hasSuffix("{") || first.hasSuffix(";")) {
            return true
        }
        guard lines.count >= 2 else { return false }
        var symbols = 0
        var indented = 0
        for scalar in sample.unicodeScalars where "{}();<>=[]".unicodeScalars.contains(scalar) { symbols += 1 }
        for line in lines where line.hasPrefix("    ") || line.hasPrefix("\t") { indented += 1 }
        let density = Double(symbols) / Double(max(sample.count, 1))
        return density > 0.05 || (Double(indented) / Double(lines.count) > 0.3 && density > 0.02)
    }

    public static func lineCount(of text: String) -> Int {
        var count = 1
        for scalar in text.unicodeScalars where scalar == "\n" { count += 1 }
        return count
    }

    /// Minimal, inert HTML-to-text used only when a copy has HTML but no plain text.
    /// It never resolves resources or runs anything; it just drops markup.
    public static func plainText(fromHTML data: Data) -> String? {
        guard var html = String(data: data.prefix(1_000_000), encoding: .utf8) ?? String(data: data.prefix(1_000_000), encoding: .isoLatin1) else {
            return nil
        }
        for tag in ["script", "style", "head"] {
            while let open = html.range(of: "<\(tag)", options: .caseInsensitive),
                  let close = html.range(of: "</\(tag)>", options: .caseInsensitive, range: open.upperBound..<html.endIndex) {
                html.removeSubrange(open.lowerBound..<close.upperBound)
            }
        }
        html = html.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        html = html.replacingOccurrences(of: "</(p|div|li|tr|h[1-6])>", with: "\n", options: [.regularExpression, .caseInsensitive])
        html = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, value) in entities { html = html.replacingOccurrences(of: entity, with: value) }
        let text = html.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
