import Foundation

/// Cheap, bounded text helpers used while processing a capture. All work is capped by length.
public enum TextAnalysis {
    public static let previewCharacterLimit = 600
    public static let previewLineLimit = 8
    public static let searchCharacterLimit = 4000

    /// A display preview that keeps line breaks but drops leading blank lines and normalises tabs.
    public static func preview(of text: String) -> String {
        let head = bounded(text, characters: previewCharacterLimit * 2)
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

    /// The first `characters` characters, also capped by size: one visible character can carry any
    /// number of combining marks, and this text is kept in memory for every row.
    static func bounded(_ text: String, characters: Int) -> String {
        let head = text.prefix(characters)
        let scalars = head.unicodeScalars.prefix(characters * 4)
        return scalars.endIndex == head.endIndex ? String(head) : String(String.UnicodeScalarView(scalars))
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
    /// It never resolves resources or runs anything; it just drops markup. One forward pass: any
    /// web page can put HTML on the clipboard, so the work must stay proportional to its size.
    public static func plainText(fromHTML data: Data) -> String? {
        let head = data.prefix(1_000_000)
        guard let html = String(data: head.count < data.count ? trimmingPartialCharacter(head) : head, encoding: .utf8)
            ?? String(data: head, encoding: .isoLatin1) else { return nil }
        let bytes = Array(html.utf8)
        // ASCII-lowercased copy for matching tag names; other bytes are unchanged.
        let lower = bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        /// Closing text known not to occur again, so a missing one is searched for only once.
        var missing: Set<String> = []

        func matches(_ text: String, at index: Int) -> Bool {
            let end = index + text.utf8.count
            return end <= lower.count && lower[index..<end].elementsEqual(text.utf8)
        }
        func find(_ text: String, from start: Int) -> Int? {
            guard !missing.contains(text), start < lower.count else { return nil }
            let needle = Array(text.utf8)
            let found = lower.withUnsafeBytes { buffer -> Int? in
                guard let base = buffer.baseAddress,
                      let hit = memmem(base + start, buffer.count - start, needle, needle.count) else { return nil }
                return UnsafeRawPointer(hit) - base
            }
            if found == nil { missing.insert(text) }
            return found
        }

        var i = 0
        scan: while i < bytes.count {
            if bytes[i] == UInt8(ascii: "<") {
                for tag in ["script", "style", "head"] where matches("<" + tag, at: i) {
                    let after = i + 1 + tag.utf8.count
                    // "<header>" is not "<head>".
                    if after < lower.count, (97...122).contains(lower[after]) { continue }
                    if let close = find("</\(tag)>", from: after) {
                        i = close + tag.utf8.count + 3
                        continue scan
                    }
                }
                if i + 1 < bytes.count, bytes[i + 1] != UInt8(ascii: ">"), let end = find(">", from: i + 1) {
                    if matches("<br", at: i) || blockEnds.contains(where: { matches($0, at: i) }) { out.append(UInt8(ascii: "\n")) }
                    i = end + 1
                    continue
                }
            } else if bytes[i] == UInt8(ascii: "&"), let (entity, value) = entities.first(where: { matches($0.0, at: i) }) {
                out.append(value)
                i += entity.utf8.count
                continue
            }
            out.append(bytes[i])
            i += 1
        }
        let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static let blockEnds = ["</p>", "</div>", "</li>", "</tr>", "</h1>", "</h2>", "</h3>", "</h4>", "</h5>", "</h6>"]
    private static let entities: [(String, UInt8)] = [
        ("&nbsp;", UInt8(ascii: " ")), ("&amp;", UInt8(ascii: "&")), ("&lt;", UInt8(ascii: "<")), ("&gt;", UInt8(ascii: ">")),
        ("&quot;", UInt8(ascii: "\"")), ("&#39;", UInt8(ascii: "'")), ("&apos;", UInt8(ascii: "'")),
    ]

    /// Drops a UTF-8 character cut in half by a size limit.
    private static func trimmingPartialCharacter(_ data: Data) -> Data {
        var end = data.endIndex
        var continuation = 0
        while end > data.startIndex, continuation < 3, data[end - 1] & 0xC0 == 0x80 { end -= 1; continuation += 1 }
        guard end > data.startIndex else { return data }
        let lead = data[end - 1]
        let needed = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0
        return continuation < needed ? data[data.startIndex..<(end - 1)] : data
    }
}
