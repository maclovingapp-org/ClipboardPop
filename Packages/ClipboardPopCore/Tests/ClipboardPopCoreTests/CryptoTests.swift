import CryptoKit
import Foundation
import Testing
@testable import ClipboardPopCore

@Suite("Encryption")
struct CryptoTests {
    let cipher = PayloadCipher(masterKey: SymmetricKey(size: .bits256))

    @Test func roundTrip() throws {
        let plain = Data("হ্যালো 👋 secret".utf8)
        let sealed = try cipher.seal(plain, context: "item:1:payload:v1")
        #expect(sealed != plain)
        #expect(try cipher.open(sealed, context: "item:1:payload:v1") == plain)
    }

    @Test func contextIsAuthenticated() throws {
        let sealed = try cipher.seal(Data("x".utf8), context: "item:A:payload:v1")
        #expect(throws: PayloadCipher.Failure.authenticationFailed) {
            try cipher.open(sealed, context: "item:B:payload:v1")
        }
    }

    @Test func tamperingIsDetected() throws {
        var sealed = try cipher.seal(Data("hello world".utf8), context: "c")
        sealed[sealed.count / 2] ^= 0xFF
        #expect(throws: PayloadCipher.Failure.authenticationFailed) {
            try cipher.open(sealed, context: "c")
        }
    }

    @Test func nonceIsFreshEachTime() throws {
        let a = try cipher.seal(Data("same".utf8), context: "c")
        let b = try cipher.seal(Data("same".utf8), context: "c")
        #expect(a != b)
    }

    @Test func fingerprintsAreKeyedAndDeterministic() {
        let other = PayloadCipher(masterKey: SymmetricKey(size: .bits256))
        let data = Data("canonical".utf8)
        #expect(cipher.fingerprint(data) == cipher.fingerprint(data))
        #expect(cipher.fingerprint(data) != other.fingerprint(data))
        #expect(cipher.fingerprint(data) != Data(SHA256.hash(data: data)))
    }

    @Test func keychainStoreRoundTripUsesIsolatedService() throws {
        // Uses a throwaway service name and removes it again; never touches the app's real key.
        let store = KeychainMasterKeyStore(service: "com.macloving.clipboardpop.tests.\(UUID().uuidString)")
        defer { try? store.deleteKey() }
        let key = SymmetricKey(size: .bits256)
        do {
            #expect(try store.loadKey() == nil)
            try store.storeNewKey(key)
        } catch .interactionNotAllowed {
            return // headless environment without a usable keychain
        }
        let loaded = try store.loadKey()
        #expect(loaded.map { $0.withUnsafeBytes { Data($0) } } == key.withUnsafeBytes { Data($0) })
        // Refuses to overwrite an existing key.
        #expect(throws: KeyStoreError.self) { try store.storeNewKey(SymmetricKey(size: .bits256)) }
        try store.deleteKey()
        #expect(try store.loadKey() == nil)
    }
}
