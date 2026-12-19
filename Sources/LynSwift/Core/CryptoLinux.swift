#if !canImport(Darwin)
import Foundation
import CLynOpenSSL

/// What `LynCrypto` is made on: the system's OpenSSL 3 (libcrypto), by its EVP functions. Every result is checked. What
/// can only fail when the system is broken (no random numbers, no memory) ends the program, as on macOS.
enum SystemCrypto {
    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = RAND_bytes(&bytes, Int32(count))
        precondition(status == 1, "CSPRNG RAND_bytes failed")
        return Data(bytes)
    }

    static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: 32)
        var length: UInt32 = 0
        let status = data.withUnsafeBytes { EVP_Digest($0.baseAddress, $0.count, &digest, &length, EVP_sha256(), nil) }
        precondition(status == 1 && length == 32, "SHA-256 failed")
        return Data(digest)
    }

    static func hmacSHA256(_ data: Data, key: Data) -> Data {
        var mac = [UInt8](repeating: 0, count: 32)
        var length: UInt32 = 0
        let result = data.withUnsafeBytes { (data: UnsafeRawBufferPointer) in
            key.withUnsafeBytes { key in
                HMAC(EVP_sha256(), key.baseAddress, Int32(key.count), data.bindMemory(to: UInt8.self).baseAddress, data.count, &mac, &length)
            }
        }
        precondition(result != nil && length == 32, "HMAC-SHA256 failed")
        return Data(mac)
    }

    static func pbkdf2SHA256(password: [UInt8], salt: [UInt8], iterations: UInt32, keyLength: Int) -> Data {
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status = password.withUnsafeBytes { password in
            PKCS5_PBKDF2_HMAC(password.bindMemory(to: CChar.self).baseAddress, Int32(password.count), salt, Int32(salt.count), Int32(iterations), EVP_sha256(), Int32(keyLength), &derived)
        }
        precondition(status == 1, "PBKDF2 derivation failed")
        return Data(derived)
    }

    static func ed25519Keypair() -> (privateKey: Data, publicKey: Data) {
        guard let context = EVP_PKEY_CTX_new_id(EVP_PKEY_ED25519, nil) else { preconditionFailure("Ed25519 isn't there") }
        defer { EVP_PKEY_CTX_free(context) }
        var key: OpaquePointer?
        guard EVP_PKEY_keygen_init(context) == 1, EVP_PKEY_keygen(context, &key) == 1, let key else { preconditionFailure("Making an Ed25519 key failed") }
        defer { EVP_PKEY_free(key) }
        var seed = [UInt8](repeating: 0, count: 32), point = seed
        var seedLength = 32, pointLength = 32
        guard EVP_PKEY_get_raw_private_key(key, &seed, &seedLength) == 1, seedLength == 32,
              EVP_PKEY_get_raw_public_key(key, &point, &pointLength) == 1, pointLength == 32 else { preconditionFailure("Reading an Ed25519 key failed") }
        return (Data(seed), Data(point))
    }

    /// privateKey: the seed, 32 bytes.
    static func ed25519Sign(_ message: Data, privateKey: Data) throws -> Data {
        defer { ERR_clear_error() }
        guard privateKey.count == 32, let key = EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, nil, [UInt8](privateKey), 32) else { throw LynFrameworkError("Invalid Ed25519 private key") }
        defer { EVP_PKEY_free(key) }
        guard let context = EVP_MD_CTX_new() else { throw LynFrameworkError("Signing failed") }
        defer { EVP_MD_CTX_free(context) }
        var signature = [UInt8](repeating: 0, count: 64)
        var length = 64
        guard EVP_DigestSignInit(context, nil, nil, nil, key) == 1,
              EVP_DigestSign(context, &signature, &length, [UInt8](message), message.count) == 1, length == 64 else { throw LynFrameworkError("Signing failed") }
        return Data(signature)
    }

    static func ed25519Verify(signature: Data, message: Data, publicKey: Data) -> Bool {
        defer { ERR_clear_error() }
        guard signature.count == 64, publicKey.count == 32,
              let key = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, nil, [UInt8](publicKey), 32) else { return false }
        defer { EVP_PKEY_free(key) }
        guard let context = EVP_MD_CTX_new() else { return false }
        defer { EVP_MD_CTX_free(context) }
        // (1 is a good signature; 0 is a wrong one, and less than 0 is an error)
        return EVP_DigestVerifyInit(context, nil, nil, nil, key) == 1
            && EVP_DigestVerify(context, [UInt8](signature), 64, [UInt8](message), message.count) == 1
    }
}
#endif
