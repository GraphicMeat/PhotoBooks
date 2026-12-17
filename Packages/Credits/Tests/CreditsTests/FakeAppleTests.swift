import Foundation
import Testing
@testable import Credits

/// The fake server reads StoreKit's signed forms like the real one
/// (`apple.js`): the wallet comes from the app transaction's
/// `appTransactionId`, a purchase counts once per `originalTransactionId`
/// and goes to the wallet in its `appAccountToken`. The fake starts empty at
/// each launch, so the same Apple account must give the same wallet ID
/// again, or a payment made before a relaunch could not find its wallet.
@Suite struct FakeAppleTests {
    /// A JWS with this payload. The fake never checks the signature.
    private func jws(_ payload: [String: Any]) throws -> String {
        func encode(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let header = encode(Data(#"{"alg":"ES256"}"#.utf8))
        return "\(header).\(encode(try JSONSerialization.data(withJSONObject: payload))).\(encode(Data("sig".utf8)))"
    }

    private func appTransaction(_ id: String, requestDate: Int) throws -> String {
        try jws(["appTransactionId": id, "bundleId": "com.graphicMeat.PhotoBooks",
                 "deviceVerificationNonce": UUID().uuidString, "requestDate": requestDate])
    }

    private func purchase(_ pack: BookPack, original: String, token: String?) throws -> String {
        var payload: [String: Any] = ["productId": pack.appStoreProductID, "originalTransactionId": original,
                                      "transactionId": original, "environment": "Xcode"]
        if let token { payload["appAccountToken"] = token }
        return try jws(payload)
    }

    @Test func theSameAppleAccountGetsTheSameWalletOnANewServer() async throws {
        let first = try await FakeCreditsServer().appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let again = try await FakeCreditsServer().appleWallet(appTransaction: appTransaction("0", requestDate: 2))
        let other = try await FakeCreditsServer().appleWallet(appTransaction: appTransaction("7", requestDate: 1))
        #expect(first.walletID == again.walletID)
        #expect(first.secret != again.secret)
        #expect(other.walletID != first.walletID)
        #expect(UUID(uuidString: first.walletID) != nil)
    }

    @Test func aSignedPurchaseCountsOnceForTheWalletInItsToken() async throws {
        let server = FakeCreditsServer()
        let grant = try await server.appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let signed = try purchase(.books3, original: "0", token: grant.walletID.uppercased())
        let account = try await server.submitAppleTransaction(signed, secret: grant.secret)
        #expect(account.booksLeft == 3)
        // Sent again (another signing of the same transaction): counted once.
        let resent = try purchase(.books3, original: "0", token: grant.walletID)
        #expect(try await server.submitAppleTransaction(resent, secret: grant.secret).booksLeft == 3)
        let next = try purchase(.books1, original: "1", token: grant.walletID)
        #expect(try await server.submitAppleTransaction(next, secret: grant.secret).booksLeft == 4)
    }

    @Test func aPaymentMadeBeforeARelaunchReachesTheSameWallet() async throws {
        let before = try await FakeCreditsServer().appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let signed = try purchase(.books1, original: "0", token: before.walletID)
        // Relaunched: a new, empty server and a new secret.
        let server = FakeCreditsServer()
        let after = try await server.appleWallet(appTransaction: appTransaction("0", requestDate: 2))
        #expect(try await server.submitAppleTransaction(signed, secret: after.secret).booksLeft == 1)
    }

    @Test func aTokenOfAnotherWalletIsCreditedThere() async throws {
        let server = FakeCreditsServer()
        let mine = try await server.appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let theirs = try await server.createWallet()
        let signed = try purchase(.books10, original: "5", token: theirs.walletID)
        #expect(try await server.submitAppleTransaction(signed, secret: mine.secret).booksLeft == 0)
        #expect(await server.booksLeft(walletID: theirs.walletID) == 10)
    }

    /// The real server would credit a wallet it knows from an earlier
    /// launch; this fake has forgotten it, so it refuses instead of crediting
    /// the wrong wallet.
    @Test func aTokenOfAnUnknownWalletIsRefused() async throws {
        let server = FakeCreditsServer()
        let grant = try await server.appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let signed = try purchase(.books1, original: "0", token: UUID().uuidString)
        await #expect(throws: CreditsError.server("not_verified")) {
            try await server.submitAppleTransaction(signed, secret: grant.secret)
        }
        #expect(await server.booksLeft(walletID: grant.walletID) == 0)
    }

    @Test func aSignedFormWithoutAPackIsRefused() async throws {
        let server = FakeCreditsServer()
        let grant = try await server.appleWallet(appTransaction: appTransaction("0", requestDate: 1))
        let tip = try jws(["productId": "com.graphicMeat.PhotoBooks.tip.coffee", "originalTransactionId": "3"])
        await #expect(throws: CreditsError.server("not_verified")) {
            try await server.submitAppleTransaction(tip, secret: grant.secret)
        }
    }

    /// The package's tests send `<pack>:<id>`: without a token it goes to the caller.
    @Test func thePlainFormStillCreditsTheCaller() async throws {
        let server = FakeCreditsServer()
        let grant = try await server.appleWallet(appTransaction: "fake-app-transaction")
        #expect(try await server.submitAppleTransaction("books3:1", secret: grant.secret).booksLeft == 3)
        #expect(try await server.submitAppleTransaction("books3:1", secret: grant.secret).booksLeft == 3)
    }
}
