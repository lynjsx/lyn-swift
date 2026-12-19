#if canImport(Darwin)
import Foundation
import CryptoKit
import CommonCrypto
import Security

/// What `LynCrypto` is made on: CryptoKit, CommonCrypto and Security.
enum SystemCrypto {
    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "CSPRNG SecRandomCopyBytes failed with status \(status)")
        return Data(bytes)
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func hmacSHA256(_ data: Data, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func pbkdf2SHA256(password: [UInt8], salt: [UInt8], iterations: UInt32, keyLength: Int) -> Data {
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status = password.withUnsafeBytes { passPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passPtr.baseAddress?.assumingMemoryBound(to: Int8.self),
                    password.count,
                    saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derived,
                    keyLength
                )
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 derivation failed with status \(status)")
        return Data(derived)
    }

    static func ed25519Keypair() -> (privateKey: Data, publicKey: Data) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation, key.publicKey.rawRepresentation)
    }

    /// privateKey: the seed, 32 bytes.
    static func ed25519Sign(_ message: Data, privateKey: Data) throws -> Data {
        try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey).signature(for: message)
    }

    static func ed25519Verify(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message)
    }
}
#endif
