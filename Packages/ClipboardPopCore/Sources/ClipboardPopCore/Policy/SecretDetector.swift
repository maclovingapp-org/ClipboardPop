import Foundation

/// A deliberately cheap, best-effort check for text that looks like a credential.
///
/// It inspects only short, single-token text with prefix/shape checks — no unbounded regex
/// scanning. It cannot recognise every secret and is not a security boundary; app exclusions,
/// confidential markers, Pause and Delete remain the primary controls.
public enum SecretDetector {
    public enum Finding: String, Sendable {
        case privateKey, accessToken, jsonWebToken, paymentCard
    }

    private static let tokenPrefixes: [String] = [
        "sk-", "sk_live_", "sk_test_", "rk_live_", "pk_live_",       // OpenAI / Stripe style
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",       // GitHub
        "glpat-",                                                    // GitLab
        "xoxb-", "xoxp-", "xoxa-", "xoxs-",                          // Slack
        "AKIA", "ASIA",                                              // AWS access key IDs
        "AIza",                                                      // Google API keys
        "SG.",                                                       // SendGrid
        "npm_", "pypi-", "shpat_", "dop_v1_", "hf_",
    ]

    public static func detect(_ text: String) -> Finding? {
        // Private key blocks can be long; check the marker cheaply on the first bytes.
        let head = text.prefix(200)
        if head.contains("-----BEGIN") && head.contains("PRIVATE KEY") { return .privateKey }

        guard text.utf8.count <= 4200 else { return nil } // long text is never a single token or card number
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12, trimmed.count <= 4096 else { return nil }
        // Only single tokens are candidates; ordinary prose is never flagged.
        if trimmed.contains(where: { $0.isWhitespace }) {
            return paymentCard(trimmed)
        }
        if isJWT(trimmed) { return .jsonWebToken }
        if tokenPrefixes.contains(where: { trimmed.hasPrefix($0) }) && trimmed.count >= 16 && hasTokenShape(trimmed) {
            return .accessToken
        }
        return paymentCard(trimmed)
    }

    private static func hasTokenShape(_ s: String) -> Bool {
        var letters = 0, digits = 0
        for scalar in s.unicodeScalars {
            if CharacterSet.letters.contains(scalar) { letters += 1 }
            else if CharacterSet.decimalDigits.contains(scalar) { digits += 1 }
            else if !"-_.=/+".unicodeScalars.contains(scalar) { return false }
        }
        return letters > 0 && digits > 0
    }

    private static func isJWT(_ s: String) -> Bool {
        guard s.hasPrefix("eyJ") else { return false }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.count >= 4 }) else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_=")
        return parts.allSatisfy { $0.unicodeScalars.allSatisfy(allowed.contains) }
    }

    /// 13–19 digits (spaces or dashes allowed) that pass the Luhn checksum.
    private static func paymentCard(_ s: String) -> Finding? {
        guard s.count <= 23 else { return nil }
        var digits: [Int] = []
        for ch in s {
            if let d = ch.wholeNumberValue, ch.isASCII { digits.append(d) }
            else if ch == " " || ch == "-" { continue }
            else { return nil }
        }
        guard (13...19).contains(digits.count) else { return nil }
        var sum = 0
        for (index, digit) in digits.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0 ? .paymentCard : nil
    }
}
