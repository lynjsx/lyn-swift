import XCTest
@testable import LynSwift

/// The same bytes on macOS and on Linux: published test vectors, and what each of the two made, which both must accept.
final class CryptoTests: LynTestCase {
    private func bytes(_ hex: String) -> Data {
        let digits = Array(hex.utf8)
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16)! })
    }

    func testDigestsAreThoseOfTheStandards() {
        // FIPS 180-4
        XCTAssertEqual(LynCrypto.sha256Hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(LynCrypto.sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(LynCrypto.sha256Hex(Data(repeating: 0x61, count: 1_000_000)), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        // RFC 4231, cases 1, 2 and 6 (a key longer than a block)
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.hmacSHA256(Data("Hi There".utf8), key: Data(repeating: 0x0b, count: 20))), "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        XCTAssertEqual(LynCrypto.hmacSHA256Hex("what do ya want for nothing?", key: "Jefe"), "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.hmacSHA256(Data("Test Using Larger Than Block-Size Key - Hash Key First".utf8), key: Data(repeating: 0xaa, count: 131))), "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
        // Nothing, with no key
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.hmacSHA256(Data(), key: Data())), "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad")
        // A part of other data doesn't start at 0
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.sha256(Data("xabcx".utf8).dropFirst().dropLast())), LynCrypto.sha256Hex("abc"))
    }

    func testPbkdf2IsThatOfRfc7914() {
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.pbkdf2SHA256(password: "passwd", salt: Data("salt".utf8), iterations: 1, keyLength: 64)),
            "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783")
        XCTAssertEqual(LynCrypto.hexEncode(LynCrypto.pbkdf2SHA256(password: "Password", salt: Data("NaCl".utf8), iterations: 80_000, keyLength: 64)),
            "4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56a1d425a1225833549adb841b51c9b3176a272bdebba1d078478f62b397f33c8d")
    }

    /// RFC 8032, section 7.1
    func testEd25519IsThatOfRfc8032() throws {
        for (seed, key, message, signature) in [
            ("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
             "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
            ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb", "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
             "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        ] {
            let privateKey = bytes(seed).base64EncodedString(), publicKey = bytes(key).base64EncodedString()
            XCTAssertTrue(LynCrypto.ed25519Verify(signature: bytes(signature), message: bytes(message), publicKeyBase64: publicKey))
            // (CryptoKit's signatures have something random in them: others than the RFC's, and as good)
            let mine = try LynCrypto.ed25519Sign(bytes(message), privateKeyBase64: privateKey)
            XCTAssertTrue(LynCrypto.ed25519Verify(signature: mine, message: bytes(message), publicKeyBase64: publicKey))
            // libsodium's form of the key
            XCTAssertNoThrow(try LynCrypto.ed25519Sign(bytes(message), privateKeyBase64: bytes(seed + key).base64EncodedString()))
            var wrong = bytes(signature)
            wrong[3] ^= 1
            XCTAssertFalse(LynCrypto.ed25519Verify(signature: wrong, message: bytes(message), publicKeyBase64: publicKey))
            XCTAssertFalse(LynCrypto.ed25519Verify(signature: bytes(signature), message: bytes(message) + [1], publicKeyBase64: publicKey))
            XCTAssertFalse(LynCrypto.ed25519Verify(signature: bytes(signature).dropLast(), message: bytes(message), publicKeyBase64: publicKey))
            XCTAssertFalse(LynCrypto.ed25519Verify(signature: Data(), message: bytes(message), publicKeyBase64: publicKey))
        }
        XCTAssertThrowsError(try LynCrypto.ed25519Sign(Data(), privateKeyBase64: "c2hvcnQ="))
        XCTAssertFalse(LynCrypto.ed25519Verify(signature: Data(count: 64), message: Data(), publicKeyBase64: "c2hvcnQ="))
        let (privateKey, publicKey) = LynCrypto.generateEd25519Keypair()
        XCTAssertEqual([privateKey, publicKey].map { Data(base64Encoded: $0)?.count }, [32, 32])
        XCTAssertTrue(LynCrypto.ed25519Verify(signature: try LynCrypto.ed25519Sign(Data("x".utf8), privateKeyBase64: privateKey), message: Data("x".utf8), publicKeyBase64: publicKey))
    }

    func testRandomBytesDiffer() {
        XCTAssertEqual(LynCrypto.randomBytes(0), Data())
        XCTAssertEqual(Set((0..<200).map { _ in LynCrypto.randomHex(16) }).count, 200)
        XCTAssertEqual(LynCrypto.randomBytes(33).count, 33)
    }

    // MARK: From one system to the other

    private static let secret = "a secret of forty characters, or so, yes"
    private static let privateKey = "nWGxne/9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A=", publicKey = "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="

    /// What this computer makes of the same things; it is printed with LYN_PRINT_CRYPTO=1 to be put into `made`.
    private static func make() throws -> [String] {
        [LynCrypto.hashPassword("Grüße, 世界", iterations: 100_000),
         LynCrypto.hmacSHA256Base64URL("token of ann", key: secret),
         try LynCrypto.ed25519Sign(Data("signed here".utf8), privateKeyBase64: privateKey).base64EncodedString()]
    }

    private static let made: [(system: String, values: [String])] = [
        ("macOS", ["pbkdf2_sha256$100000$5uw0DrtqNnJZAf9F1BP4Xg$uI01YAzVZC7WXo3UecAL0MPbEU1sn5ddS8WTK6-gn5E", "6vspGB-GGozmC4RTO7_WalJWUy73YjnapDNW9XG0TDE", "TjiQh6ABEHzJYPtDJ4AQLA6Q3e2ciLOTfMkYK567Hm1+RhX6os1GRAIfJ0Odu5QREgbF0+PjN9QYiDdgGOtpCg=="]),
        ("Linux", ["pbkdf2_sha256$100000$h0lCQBj6eKtPiiRNmVd4IA$-gC1O89_bY41fzH_eOgrB47n1xw8hyvjRnfkT3Y_AJo", "6vspGB-GGozmC4RTO7_WalJWUy73YjnapDNW9XG0TDE", "ZsZUAxTjcptfJf/+SgUIisGjdJvSuZX2hMVSbzrUZe28Gxor7CblUAXrqNQro+C0lXRpFzAQLAnBhBeJZkh6DQ=="]),
    ]

    func testWhatOneSystemMadeTheOtherAccepts() throws {
        let here = try Self.make()
        if ProcessInfo.processInfo.environment["LYN_PRINT_CRYPTO"] != nil { print("CRYPTO", here) }
        for (system, values) in Self.made + [("here", here)] {
            XCTAssertTrue(LynCrypto.verifyPassword("Grüße, 世界", against: values[0]), system)
            XCTAssertFalse(LynCrypto.verifyPassword("Gruesse, 世界", against: values[0]), system)
            XCTAssertEqual(values[1], here[1], system)
            let signature = try XCTUnwrap(Data(base64Encoded: values[2]))
            XCTAssertTrue(LynCrypto.ed25519Verify(signature: signature, message: Data("signed here".utf8), publicKeyBase64: Self.publicKey), system)
            XCTAssertFalse(LynCrypto.ed25519Verify(signature: signature, message: Data("signed there".utf8), publicKeyBase64: Self.publicKey), system)
        }
    }
}
