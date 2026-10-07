import Security
import XCTest
@testable import Spine

@MainActor
final class SpineTests: XCTestCase {
    func testCanonicalAddressDropsTrackingAndFragment() {
        let url = URL(string: "https://example.com/essay?utm_source=x&b=2&a=1&fbclid=abc#part-2")!
        XCTAssertEqual(Canonical.url(url).absoluteString, "https://example.com/essay?a=1&b=2")
        XCTAssertEqual(ArticleRecord.id(for: url), ArticleRecord.id(for: URL(string: "https://example.com/essay?a=1&b=2")!))
    }

    func testLinksAreFoundInSharedText() {
        XCTAssertEqual(Links.first(in: "https://paulgraham.com/greatwork.html")?.host(), "paulgraham.com")
        XCTAssertEqual(Links.first(in: "paulgraham.com/greatwork.html")?.absoluteString, "https://paulgraham.com/greatwork.html")
        XCTAssertEqual(Links.first(in: "Read this: https://example.org/a-piece and tell me")?.host(), "example.org")
        XCTAssertNil(Links.first(in: "no link here"))
    }

    func testFormEncodingEscapesReservedCharacters() {
        let form = ChatGPTAccount.form([("scope", "openid profile"), ("redirect_uri", "http://127.0.0.1:4000/auth/callback"), ("x", "a+b&c")])
        XCTAssertEqual(form, "scope=openid%20profile&redirect_uri=http%3A%2F%2F127.0.0.1%3A4000%2Fauth%2Fcallback&x=a%2Bb%26c")
    }

    func testPKCEChallengeIsBase64URLWithoutPadding() {
        // RFC 7636, appendix B.
        XCTAssertEqual(ChatGPTAccount.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testUsageLimitsAreExplained() {
        let limit = ReadError.explain(status: 429, body: ["error": ["code": "subscription_sharing_usage_limit_exceeded"]])
        XCTAssertEqual(limit.code, "limit")
        let plan = ReadError.explain(status: 403, body: ["error": ["code": "subscription_sharing_user_not_eligible"]])
        XCTAssertEqual(plan.code, "chatgpt-plan")
        let signIn = ReadError.explain(status: 401, body: ["detail": "nope"])
        XCTAssertEqual(signIn.code, "chatgpt-signin")
    }

    func testPagesDecodeInTheirDeclaredEncoding() {
        let latin = "<meta charset=\"iso-8859-1\"><p>Café</p>".data(using: .isoLatin1)!
        XCTAssertTrue(Fetcher.decode(latin, encoding: nil).contains("Café"))
        XCTAssertTrue(Fetcher.decode(Data("<p>Naïve</p>".utf8), encoding: "utf-8").contains("Naïve"))
    }

    /// The DER Spine builds from a JWK must be the key Security itself writes.
    func testRSAKeysFromJWKMatchSecurity() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(privateKey))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, &error) as Data?)
        let (modulus, exponent) = try XCTUnwrap(Self.split(der))
        XCTAssertEqual(DER.sequence([DER.integer(modulus), DER.integer(exponent)]), der)
    }

    /// A signed ID token checks out against its key, and a changed one doesn't.
    func testIDTokenSignaturesAreChecked() throws {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
        var error: Unmanaged<CFError>?
        let privateKey = try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(try XCTUnwrap(SecKeyCopyPublicKey(privateKey)), &error) as Data?)
        let (modulus, exponent) = try XCTUnwrap(Self.split(der))
        let jwk: [String: Any] = ["kty": "RSA", "alg": "RS256", "kid": "k1", "n": modulus.base64URL, "e": exponent.base64URL]
        let signed = "\(Data(#"{"alg":"RS256","kid":"k1"}"#.utf8).base64URL).\(Data(#"{"iss":"https://auth.openai.com"}"#.utf8).base64URL)"
        let signature = try XCTUnwrap(SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, &error) as Data?)
        XCTAssertNoThrow(try IDToken.check(signature: signature.base64URL, signed: signed, jwk: jwk))
        XCTAssertThrowsError(try IDToken.check(signature: signature.base64URL, signed: signed + "x", jwk: jwk))
    }

    /// The modulus and exponent of a PKCS #1 RSA public key.
    private static func split(_ der: Data) -> (Data, Data)? {
        var bytes = [UInt8](der)[...]
        func length() -> Int {
            let first = Int(bytes.removeFirst())
            if first < 0x80 { return first }
            var value = 0
            for _ in 0..<(first & 0x7f) { value = value << 8 | Int(bytes.removeFirst()) }
            return value
        }
        guard bytes.removeFirst() == 0x30 else { return nil }
        _ = length()
        guard bytes.removeFirst() == 0x02 else { return nil }
        let modulusLength = length()
        let modulus = Data(bytes.prefix(modulusLength))
        bytes = bytes.dropFirst(modulusLength)
        guard bytes.removeFirst() == 0x02 else { return nil }
        let exponentLength = length()
        let exponent = Data(bytes.prefix(exponentLength))
        return (modulus, exponent)
    }
}
