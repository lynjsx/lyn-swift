import Foundation

/// Cryptographic primitives for Lyn-Swift (H-15, H-16, H-17, H-18). The system does them, see `SystemCrypto`: CryptoKit,
/// CommonCrypto and Security on macOS, OpenSSL 3 on Linux. Both give the same bytes.
/// - CSPRNG (no PRNG fallback)
/// - Constant-time byte comparison
/// - SHA-256 & HMAC-SHA256
/// - PBKDF2-HMAC-SHA256 (>= 600,000 iterations)
/// - Ed25519 asymmetric signing/verification
public enum LynCrypto {
    public static let defaultPbkdf2Iterations: UInt32 = 600_000
    public static let minPbkdf2Iterations: UInt32 = 100_000
    public static let maxPbkdf2Iterations: UInt32 = 2_000_000

    /// Generates cryptographically secure random bytes from the OS CSPRNG (H-16).
    public static func randomBytes(_ count: Int) -> Data {
        precondition(count >= 0, "randomBytes count must be non-negative")
        if count == 0 { return Data() }
        return SystemCrypto.randomBytes(count)
    }

    public static func randomHex(_ byteCount: Int) -> String {
        hexEncode(randomBytes(byteCount))
    }

    public static func randomBase64URL(_ byteCount: Int) -> String {
        base64URLEncode(randomBytes(byteCount))
    }

    /// Constant-time comparison for secrets, HMACs, CSRF tokens, and signatures (H-16).
    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        let aBytes = [UInt8](a)
        let bBytes = [UInt8](b)
        if aBytes.count != bBytes.count {
            // Still perform dummy loop over aBytes to avoid early exit leak on matching prefix
            var diff: UInt8 = 1
            for byte in aBytes { diff |= byte ^ byte }
            return diff == 0
        }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        constantTimeEquals(Data(a.utf8), Data(b.utf8))
    }

    public static func sha256(_ data: Data) -> Data {
        SystemCrypto.sha256(data)
    }

    public static func sha256Hex(_ data: Data) -> String {
        hexEncode(sha256(data))
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    public static func hmacSHA256(_ data: Data, key: Data) -> Data {
        SystemCrypto.hmacSHA256(data, key: key)
    }

    public static func hmacSHA256Hex(_ string: String, key: String) -> String {
        hexEncode(hmacSHA256(Data(string.utf8), key: Data(key.utf8)))
    }

    public static func hmacSHA256Base64URL(_ string: String, key: String) -> String {
        base64URLEncode(hmacSHA256(Data(string.utf8), key: Data(key.utf8)))
    }

    /// PBKDF2-HMAC-SHA256 key derivation with bounded iteration count (H-15).
    public static func pbkdf2SHA256(password: String, salt: Data, iterations: UInt32, keyLength: Int = 32) -> Data {
        SystemCrypto.pbkdf2SHA256(password: Array(password.utf8), salt: [UInt8](salt), iterations: iterations, keyLength: keyLength)
    }

    /// Hashes a password with PBKDF2-HMAC-SHA256 (`pbkdf2_sha256$<iterations>$<b64salt>$<b64hash>`).
    public static func hashPassword(_ password: String, iterations: UInt32 = defaultPbkdf2Iterations) -> String {
        let clamped = max(minPbkdf2Iterations, min(maxPbkdf2Iterations, iterations))
        let salt = randomBytes(16)
        let hash = pbkdf2SHA256(password: password, salt: salt, iterations: clamped, keyLength: 32)
        return "pbkdf2_sha256$\(clamped)$\(base64URLEncode(salt))$\(base64URLEncode(hash))"
    }

    /// Verifies a password hash in constant time, rejecting attacker-controlled out-of-bounds iterations (H-15).
    public static func verifyPassword(_ password: String, against encoded: String) -> Bool {
        let parts = encoded.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "pbkdf2_sha256" else { return false }
        guard let iterations = UInt32(parts[1]),
              iterations >= minPbkdf2Iterations,
              iterations <= maxPbkdf2Iterations,
              let salt = base64URLDecode(String(parts[2])),
              let expected = base64URLDecode(String(parts[3])),
              expected.count == 32
        else { return false }
        let actual = pbkdf2SHA256(password: password, salt: salt, iterations: iterations, keyLength: 32)
        return constantTimeEquals(actual, expected)
    }

    /// Returns true if a stored password hash uses weaker parameters than current defaults (H-15).
    public static func passwordNeedsRehash(_ encoded: String, targetIterations: UInt32 = defaultPbkdf2Iterations) -> Bool {
        let parts = encoded.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "pbkdf2_sha256", let iterations = UInt32(parts[1]) else {
            return true
        }
        return iterations < targetIterations
    }

    // MARK: - Ed25519 (ServiceAuth asymmetric signing, H-18)

    public static func generateEd25519Keypair() -> (privateKeyBase64: String, publicKeyBase64: String) {
        let (privateKey, publicKey) = SystemCrypto.ed25519Keypair()
        return (privateKey.base64EncodedString(), publicKey.base64EncodedString())
    }

    public static func ed25519Sign(_ message: Data, privateKeyBase64: String) throws -> Data {
        guard let raw = Data(base64Encoded: privateKeyBase64) else {
            throw LynFrameworkError("Invalid Ed25519 private key encoding")
        }
        // Accept both 32-byte raw seed and 64-byte libsodium seed||pubkey
        let seed = raw.count == 64 ? raw.prefix(32) : raw
        return try SystemCrypto.ed25519Sign(message, privateKey: Data(seed))
    }

    public static func ed25519Verify(signature: Data, message: Data, publicKeyBase64: String) -> Bool {
        guard let raw = Data(base64Encoded: publicKeyBase64) else { return false }
        return SystemCrypto.ed25519Verify(signature: signature, message: message, publicKey: raw)
    }

    // MARK: - Encodings

    public static func hexEncode(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for byte in data {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ string: String) -> Data? {
        var b64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }
}
