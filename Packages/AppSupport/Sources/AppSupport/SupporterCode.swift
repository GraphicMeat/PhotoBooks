import CryptoKit
import Foundation

/// A Developer ID donation receipt. graphicmeat.com asks Stripe whether a
/// checkout session was paid through the donate flow and, if so, signs
/// `"photobooks-supporter-v1:" + sessionID` with Ed25519. The code is
/// `v1.<sessionID>.<base64url signature>`; the app checks it offline against
/// the public key below. The site's matching code lives in
/// graphicmeat.com/supporter-codes.js, and both test suites share one vector.
public enum SupporterCode {
    /// Public half of the site's PHOTOBOOKS_SUPPORTER_SIGNING_KEY.
    public static let productionPublicKey = publicKey(base64URL: "xhFzt9erzKPyWXaYrHbCp2B9HGqPE5fAfkejm4BlQGY")!

    private static let context = "photobooks-supporter-v1:"

    public static func isValid(_ code: String, publicKey: Data = productionPublicKey) -> Bool {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "v1",
              parts[1].hasPrefix("cs_"),
              let signature = data(base64URL: String(parts[2])),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        else { return false }
        return key.isValidSignature(signature, for: Data((context + parts[1]).utf8))
    }

    /// Normalizes what a donor pasted (surrounding whitespace) to the stored form.
    static func normalized(_ code: String) -> String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A raw 32-byte Ed25519 public key from unpadded base64url (a JWK `x`).
    public static func publicKey(base64URL: String) -> Data? {
        guard let key = data(base64URL: base64URL), key.count == 32 else { return nil }
        return key
    }

    /// Foundation decodes only standard, padded base64.
    private static func data(base64URL: String) -> Data? {
        guard !base64URL.isEmpty,
              base64URL.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        var base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
