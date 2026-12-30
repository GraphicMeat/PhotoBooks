import CryptoKit
import Foundation

/// Which payment system issued a receipt or pass. Only debug, TestFlight and
/// App Review builds accept `sandbox`.
public enum CreditsEnvironment: String, Codable, Sendable {
    case production, sandbox
}

/// Checks the server's signed tokens offline. A token is
/// `v1.<base64url(JSON payload)>.<base64url(Ed25519 signature)>`, and the
/// signature covers `context + <base64url payload>` as received.
public struct ReceiptVerifier: Sendable {
    /// Public half of the site's signing key for receipts and passes. The
    /// server still names it PHOTOBOOKS_SUPPORTER_SIGNING_KEY.
    public static let productionPublicKey = SignedToken.data(base64URL: "xhFzt9erzKPyWXaYrHbCp2B9HGqPE5fAfkejm4BlQGY")!

    private static let receiptContext = "photobooks-unlock-v1:"
    private static let passContext = "photobooks-lifetime-v1:"

    private struct ReceiptPayload: Decodable {
        let v: Int
        let digest: String
        let env: CreditsEnvironment
        /// What it cost: 0 with Lifetime. Receipts made before 2027 have none.
        let credits: Int?
    }

    /// A valid receipt: which credit of the book it is, and whether a credit
    /// was spent on it (nil: an older receipt that does not say).
    struct Receipt {
        let credit: Int
        let wasPaid: Bool?
    }

    private struct PassPayload: Decodable {
        let v: Int
        let wallet: String
        let env: CreditsEnvironment
        let exp: TimeInterval
    }

    public let publicKey: Data
    public let accepted: Set<CreditsEnvironment>

    public init(publicKey: Data, accepted: Set<CreditsEnvironment>) {
        self.publicKey = publicKey
        self.accepted = accepted
    }

    /// True when the receipt is signed by the key, from an accepted
    /// environment, and was issued for exactly this baseline. An empty
    /// baseline is never valid.
    public func isValid(_ record: UnlockRecord) -> Bool {
        receipt(of: record) != nil
    }

    func receipt(of record: UnlockRecord) -> Receipt? {
        guard !record.baseline.isEmpty,
              let payload = SignedToken.payload(of: record.receipt, context: Self.receiptContext, publicKey: publicKey),
              let receipt = try? JSONDecoder().decode(ReceiptPayload.self, from: payload),
              receipt.v == 1, accepted.contains(receipt.env),
              let credit = (1...BookPrice.lastCreditNumber).first(where: {
                  receipt.digest == BookUnlockRule.digest(of: record.baseline, credit: $0)
              })
        else { return nil }
        return Receipt(credit: credit, wasPaid: receipt.credits.map { $0 > 0 })
    }

    /// True when the lifetime pass is signed by the key, from an accepted
    /// environment, belongs to `walletID`, and `now` is before its expiry.
    public func passIsValid(_ pass: String, walletID: String, now: Date) -> Bool {
        guard let payload = SignedToken.payload(of: pass, context: Self.passContext, publicKey: publicKey),
              let decoded = try? JSONDecoder().decode(PassPayload.self, from: payload)
        else { return false }
        return decoded.v == 1 && accepted.contains(decoded.env) && decoded.wallet == walletID
            && now < Date(timeIntervalSince1970: decoded.exp)
    }
}

enum SignedToken {
    /// The payload bytes, only when the token is well formed and its signature
    /// over `context + <payload text>` is valid. The signature covers the text
    /// as received, and callers decode the JSON only after this check.
    static func payload(of token: String, context: String, publicKey: Data) -> Data? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "v1",
              let signature = data(base64URL: String(parts[2])), signature.count == 64,
              let payload = data(base64URL: String(parts[1])),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: Data((context + parts[1]).utf8))
        else { return nil }
        return payload
    }

    /// Strict unpadded base64url: only `A-Z a-z 0-9 - _`, and the text must be
    /// the canonical encoding of the bytes it decodes to.
    static func data(base64URL: String) -> Data? {
        guard !base64URL.isEmpty,
              base64URL.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        var base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), data.base64EncodedString() == base64 else { return nil }
        return data
    }
}
