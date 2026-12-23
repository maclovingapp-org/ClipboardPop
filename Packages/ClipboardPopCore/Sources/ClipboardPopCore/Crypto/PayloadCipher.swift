import CryptoKit
import Foundation

/// Authenticated encryption for everything ClipboardPop persists about clipboard content.
///
/// A random 256-bit master key (held in the Keychain) is expanded with HKDF into two
/// independent subkeys: one for AES-GCM encryption and one for HMAC-SHA256 fingerprints used
/// for de-duplication. Each ciphertext is bound to its record and field through the
/// authenticated associated data, so blobs cannot be swapped between rows undetected.
public struct PayloadCipher: Sendable {
    public enum Failure: Error, Equatable {
        case sealFailed
        case authenticationFailed
    }

    private let encryptionKey: SymmetricKey
    private let fingerprintKey: SymmetricKey

    public static let formatVersion: UInt8 = 1

    public init(masterKey: SymmetricKey) {
        let salt = Data("ClipboardPop.salt.v1".utf8)
        encryptionKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: masterKey, salt: salt, info: Data("ClipboardPop.aes-gcm.v1".utf8), outputByteCount: 32)
        fingerprintKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: masterKey, salt: salt, info: Data("ClipboardPop.hmac.v1".utf8), outputByteCount: 32)
    }

    public static func generateMasterKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    /// Returns `version || nonce || ciphertext || tag`.
    public func seal(_ plaintext: Data, context: String) throws(Failure) -> Data {
        do {
            let box = try AES.GCM.seal(plaintext, using: encryptionKey, authenticating: Data(context.utf8))
            guard let combined = box.combined else { throw Failure.sealFailed }
            var out = Data([Self.formatVersion])
            out.append(combined)
            return out
        } catch {
            throw .sealFailed
        }
    }

    public func open(_ sealed: Data, context: String) throws(Failure) -> Data {
        guard sealed.first == Self.formatVersion else { throw .authenticationFailed }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed.dropFirst())
            return try AES.GCM.open(box, using: encryptionKey, authenticating: Data(context.utf8))
        } catch {
            throw .authenticationFailed
        }
    }

    /// Keyed fingerprint for de-duplication. Without the key it reveals nothing about the content.
    public func fingerprint(_ canonical: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: canonical, using: fingerprintKey))
    }
}
