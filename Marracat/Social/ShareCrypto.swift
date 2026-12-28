import CryptoKit
import Foundation
import Security

/// End-to-end encryption for products shared between friends.
///
/// Byte for byte the same scheme as the website's src/e2ee.js, so a share
/// sealed on either opens on the other; ShareCryptoTests and the website's
/// e2ee test both check one fixed test vector.
///
///   ECDH (P-256) between a fresh ephemeral key and the recipient device's key
///   HKDF-SHA256, salt = ephemeral public key || recipient public key (65 bytes each),
///                info = "marracat-share-v1"
///   AES-256-GCM, 12-byte nonce, the 16-byte tag appended to the ciphertext
///   plaintext = JSON with sorted keys: {"note":"…","product_id":"…"}
///
/// Version 2 (2026-12-28) adds a quantum-safe key agreement on top, so a share
/// recorded today cannot be opened later by a quantum computer that breaks
/// P-256. A device on iOS 26 or later also publishes an ML-KEM-768 key
/// (CryptoKit's MLKEM768, FIPS 203); the sender encapsulates to it and both
/// secrets go into the key:
///
///   ikm  = ECDH secret (32 bytes) || ML-KEM shared secret (32 bytes)
///   salt = ephemeral public key || recipient public key || ML-KEM ciphertext (1088 bytes)
///   info = "marracat-share-v2"
///   the envelope gains kem_ct, the ML-KEM ciphertext
///
/// Opening it needs both this phone's P-256 key and its ML-KEM key. A device
/// with no ML-KEM key (an older build, or iOS 17 to 25) is still sent version
/// 1, and a version 1 envelope still opens. An envelope is version 2 exactly
/// when it has kem_ct. The website's e2ee.js does the same with a JavaScript
/// ML-KEM; both test suites open one shared version 2 vector, and each opens
/// an envelope the other sealed.
enum ShareCrypto {
    struct Envelope: Codable, Equatable {
        let ephemeral_key: String
        let nonce: String
        let ciphertext: String
        /// The ML-KEM-768 ciphertext, present on a version 2 envelope.
        var kem_ct: String? = nil
    }
    struct Message: Codable, Equatable {
        let product_id: String
        let note: String
    }
    enum Failure: Error { case badKey, badEnvelope }

    private static let info = Data("marracat-share-v1".utf8)
    private static let infoV2 = Data("marracat-share-v2".utf8)
    /// Byte lengths of the ML-KEM-768 values that travel or are stored.
    enum KEMSize { static let publicKey = 1184, ciphertext = 1088, seed = 64 }

    /// True where the system has ML-KEM (iOS 26 and later).
    static var hasKEM: Bool { if #available(iOS 26.0, macOS 26.0, *) { true } else { false } }

    /// A new ML-KEM-768 key for this phone: the 64-byte seed to keep in the
    /// Keychain and the public key to publish. Nil below iOS 26.
    static func newKEMKey() -> (seed: Data, publicKey: String)? {
        guard #available(iOS 26.0, macOS 26.0, *), let key = try? MLKEM768.PrivateKey.generate() else { return nil }
        return (key.seedRepresentation, key.publicKey.rawRepresentation.base64EncodedString())
    }

    /// The public key a stored seed belongs to, to publish it again.
    static func kemPublicKey(seed: Data) -> String? {
        guard #available(iOS 26.0, macOS 26.0, *),
              let key = try? MLKEM768.PrivateKey(seedRepresentation: seed, publicKey: nil) else { return nil }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    /// The version 2 key: both secrets in, bound to both public keys and the
    /// ML-KEM ciphertext.
    private static func keyV2(_ secret: SharedSecret, kemSecret: SymmetricKey, ephemeral: Data, recipient: Data, kemCiphertext: Data) -> SymmetricKey {
        let ikm = secret.withUnsafeBytes { Data($0) } + kemSecret.withUnsafeBytes { Data($0) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: ephemeral + recipient + kemCiphertext,
                                      info: infoV2, outputByteCount: 32)
    }

    /// The exact bytes sealed. Sorted keys and unescaped slashes, to match
    /// JavaScript's JSON.stringify of the same object.
    static func plaintext(_ m: Message) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(m)
    }

    private static func key(_ secret: SharedSecret, ephemeral: Data, recipient: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + recipient, sharedInfo: info, outputByteCount: 32)
    }

    /// Seal `message` for one device. With `kemKey`, the device's ML-KEM public
    /// key, and a system that has ML-KEM, the envelope is version 2; otherwise
    /// version 1. `ephemeral` and `nonce` are only passed by tests, to reproduce
    /// the shared vector.
    static func seal(_ message: Message, to recipientPublic: String, kemKey: String? = nil,
                     ephemeral: P256.KeyAgreement.PrivateKey = .init(),
                     nonce: AES.GCM.Nonce = .init()) throws -> Envelope {
        guard let raw = Data(base64Encoded: recipientPublic), raw.count == 65, raw.first == 4,
              let recipient = try? P256.KeyAgreement.PublicKey(x963Representation: raw) else { throw Failure.badKey }
        let ephemeralRaw = ephemeral.publicKey.x963Representation
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        if let kemKey, #available(iOS 26.0, macOS 26.0, *) {
            guard let kemRaw = Data(base64Encoded: kemKey), kemRaw.count == KEMSize.publicKey,
                  let kemPublic = try? MLKEM768.PublicKey(rawRepresentation: kemRaw) else { throw Failure.badKey }
            let encapsulated = try kemPublic.encapsulate()
            let k = keyV2(secret, kemSecret: encapsulated.sharedSecret, ephemeral: ephemeralRaw, recipient: raw, kemCiphertext: encapsulated.encapsulated)
            let box = try AES.GCM.seal(try plaintext(message), using: k, nonce: nonce)
            return Envelope(ephemeral_key: ephemeralRaw.base64EncodedString(),
                            nonce: Data(box.nonce).base64EncodedString(),
                            ciphertext: (box.ciphertext + box.tag).base64EncodedString(),
                            kem_ct: encapsulated.encapsulated.base64EncodedString())
        }
        let box = try AES.GCM.seal(try plaintext(message), using: key(secret, ephemeral: ephemeralRaw, recipient: raw), nonce: nonce)
        return Envelope(ephemeral_key: ephemeralRaw.base64EncodedString(),
                        nonce: Data(box.nonce).base64EncodedString(),
                        ciphertext: (box.ciphertext + box.tag).base64EncodedString())
    }

    /// Open an envelope sealed for this device. A version 2 envelope needs
    /// `kemSeed`, this phone's ML-KEM seed. Throws if it was tampered with, or
    /// if a version 2 envelope arrives with no seed (or no ML-KEM) to open it.
    static func open(_ envelope: Envelope, with device: P256.KeyAgreement.PrivateKey, kemSeed: Data? = nil) throws -> Message {
        guard let ephemeralRaw = Data(base64Encoded: envelope.ephemeral_key),
              let ephemeral = try? P256.KeyAgreement.PublicKey(x963Representation: ephemeralRaw),
              let nonceData = Data(base64Encoded: envelope.nonce), let nonce = try? AES.GCM.Nonce(data: nonceData),
              let sealed = Data(base64Encoded: envelope.ciphertext), sealed.count > 16 else { throw Failure.badEnvelope }
        let secret = try device.sharedSecretFromKeyAgreement(with: ephemeral)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        let recipientRaw = device.publicKey.x963Representation
        if let kemText = envelope.kem_ct {
            guard #available(iOS 26.0, macOS 26.0, *), let kemSeed,
                  let kemCiphertext = Data(base64Encoded: kemText), kemCiphertext.count == KEMSize.ciphertext,
                  let kemPrivate = try? MLKEM768.PrivateKey(seedRepresentation: kemSeed, publicKey: nil) else { throw Failure.badEnvelope }
            let kemSecret = try kemPrivate.decapsulate(kemCiphertext)
            let k = keyV2(secret, kemSecret: kemSecret, ephemeral: ephemeralRaw, recipient: recipientRaw, kemCiphertext: kemCiphertext)
            return try JSONDecoder().decode(Message.self, from: try AES.GCM.open(box, using: k))
        }
        let plain = try AES.GCM.open(box, using: key(secret, ephemeral: ephemeralRaw, recipient: recipientRaw))
        return try JSONDecoder().decode(Message.self, from: plain)
    }
}

/// This phone's own keys for shares, one set per signed-in account: the P-256
/// key pair and, on iOS 26 and later, the ML-KEM-768 seed. They stay in the
/// Keychain, readable only on this device after first unlock, never backed up
/// or synced.
enum DeviceKey {
    /// `kemSeed` and `kemPublished` are absent on an entry saved before
    /// 2026-12-28. The seed is saved before its public key is sent, so a phone
    /// never publishes a key it could fail to keep; `kemPublished` turns true
    /// once the server has it.
    struct Stored: Codable { let deviceID: String; let privateKey: Data; var kemSeed: Data? = nil; var kemPublished: Bool? = nil }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.divinedavis.marracat.share-key",
         kSecAttrAccount as String: account]
    }
    static func load(for account: String) -> (id: String, key: P256.KeyAgreement.PrivateKey, kemSeed: Data?, kemPublished: Bool)? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: stored.privateKey) else { return nil }
        return (stored.deviceID, key, stored.kemSeed, stored.kemPublished ?? false)
    }
    static func save(_ key: P256.KeyAgreement.PrivateKey, deviceID: String, for account: String,
                     kemSeed: Data? = nil, kemPublished: Bool = false) {
        remove(for: account)
        var q = query(account)
        q[kSecValueData as String] = try? JSONEncoder().encode(
            Stored(deviceID: deviceID, privateKey: key.rawRepresentation, kemSeed: kemSeed, kemPublished: kemSeed == nil ? nil : kemPublished))
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func remove(for account: String) { SecItemDelete(query(account) as CFDictionary) }
}
