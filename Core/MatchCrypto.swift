import CryptoKit
import Foundation

/// A match locked to one person's phone. The organizer's phone makes a
/// throwaway key, combines it with the giver's public key, and seals the
/// receiver's id. Only the giver's private key can open it, so the organizer
/// (and anyone else in the shared iCloud zone) can't read who drew whom.
struct SealedMatch: Equatable {
    var ephemeralKey: Data
    var box: Data
}

enum MatchCrypto {
    enum Failure: Error { case badKey, cannotOpen }

    private static let salt = Data("secret-santa-match-v1".utf8)

    static func seal(receiverID: String, giverID: String, to giverPublicKey: Data) throws -> SealedMatch {
        guard let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: giverPublicKey) else {
            throw Failure.badKey
        }
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let key = try symmetricKey(secret: eph.sharedSecretFromKeyAgreement(with: pub),
                                   ephemeral: eph.publicKey.rawRepresentation, recipient: giverPublicKey)
        let box = try ChaChaPoly.seal(Data(receiverID.utf8), using: key,
                                      authenticating: Data(giverID.utf8))
        return SealedMatch(ephemeralKey: eph.publicKey.rawRepresentation, box: box.combined)
    }

    static func open(_ sealed: SealedMatch, giverID: String,
                     with privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> String {
        guard let eph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: sealed.ephemeralKey) else {
            throw Failure.badKey
        }
        let key = try symmetricKey(secret: privateKey.sharedSecretFromKeyAgreement(with: eph),
                                   ephemeral: sealed.ephemeralKey,
                                   recipient: privateKey.publicKey.rawRepresentation)
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed.box),
              let plain = try? ChaChaPoly.open(box, using: key, authenticating: Data(giverID.utf8)),
              let id = String(data: plain, encoding: .utf8) else {
            throw Failure.cannotOpen
        }
        return id
    }

    private static func symmetricKey(secret: SharedSecret, ephemeral: Data, recipient: Data) throws -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                       sharedInfo: ephemeral + recipient, outputByteCount: 32)
    }
}

/// Private keys live in the iCloud Keychain, so a new phone or a reinstall
/// signed into the same Apple Account can still open its match.
enum KeyStore {
    private static let service = "com.our-millionaireideas.secretsanta.match-key"

    /// One key per person per group.
    static func account(group: GiftGroup, personID: String) -> String {
        "\(group.id)|\(personID)"
    }

    static func key(for account: String) -> Curve25519.KeyAgreement.PrivateKey? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else {
            return nil
        }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    /// Returns the existing key or makes and saves a new one.
    static func keyOrNew(for account: String) -> Curve25519.KeyAgreement.PrivateKey {
        if let k = key(for: account) { return k }
        let k = Curve25519.KeyAgreement.PrivateKey()
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: k.rawRepresentation,
        ]
        SecItemAdd(add as CFDictionary, nil)
        return k
    }
}
