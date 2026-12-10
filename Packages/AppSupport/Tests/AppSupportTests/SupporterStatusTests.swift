import Foundation
import Testing
@testable import AppSupport

@Suite struct SupporterStatusTests {
    private func emptyDefaults() -> UserDefaults {
        let suite = "SupporterStatusTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func nobodyIsASupporterByDefault() {
        #expect(!SupporterStatus.isSupporter(defaults: emptyDefaults()))
    }

    // Developer ID donations: graphicmeat.com signs a code once Stripe confirms
    // the payment. The vector is shared with the site's tests
    // (test/fixtures/photobooks-supporter-vector.json) and uses a test key.

    private struct Vector: Decodable { let publicKey: String; let code: String }
    private static let vector: Vector = {
        let url = Bundle.module.url(forResource: "photobooks-supporter-vector", withExtension: "json",
                                    subdirectory: "Fixtures")!
        return try! JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }()
    private var testKey: Data { SupporterCode.publicKey(base64URL: Self.vector.publicKey)! }

    @Test func aSignedCodeVerifies() {
        #expect(SupporterCode.isValid(Self.vector.code, publicKey: testKey))
    }

    @Test func aCodeSignedByAnotherKeyIsRejected() {
        #expect(!SupporterCode.isValid(Self.vector.code, publicKey: SupporterCode.productionPublicKey))
    }

    @Test func aTamperedCodeIsRejected() {
        let code = Self.vector.code
        let otherSession = code.replacingOccurrences(of: "cs_test_a1B2", with: "cs_test_a1B3")
        var signature = Array(code)
        signature[signature.count - 3] = signature[signature.count - 3] == "A" ? "B" : "A"
        #expect(!SupporterCode.isValid(otherSession, publicKey: testKey))
        #expect(!SupporterCode.isValid(String(signature), publicKey: testKey))
    }

    @Test(arguments: ["", "v1", "v1..", "v2.cs_test_abc.xyz", "v1.cs_test_abc", "v1.cs_test_abc.!!!", "not a code"])
    func malformedCodesAreRejected(code: String) {
        #expect(!SupporterCode.isValid(code, publicKey: testKey))
    }

    @Test func pastedCodesMayCarryWhitespace() {
        #expect(SupporterCode.isValid("  \(Self.vector.code)\n", publicKey: testKey))
    }

    @Test func donationLinkWithAValidCodeMakesASupporter() {
        let defaults = emptyDefaults()
        let link = URL(string: "photobooks://donated?code=\(Self.vector.code)")!
        #expect(SupporterStatus.handle(link, defaults: defaults, publicKey: testKey))
        #expect(SupporterStatus.isSupporter(defaults: defaults))
        #expect(SupporterStatus.savedCode(defaults: defaults) == Self.vector.code)
    }

    @Test(arguments: ["photobooks://donated", "photobooks://donated?code=v1.cs_test_abc.xyz"])
    func donationLinkWithoutAValidCodeChangesNothing(link: String) {
        let defaults = emptyDefaults()
        #expect(!SupporterStatus.handle(URL(string: link)!, defaults: defaults, publicKey: testKey))
        #expect(!SupporterStatus.isSupporter(defaults: defaults))
    }

    @Test func redeemingAPastedCodeMakesASupporter() {
        let defaults = emptyDefaults()
        #expect(!SupporterStatus.redeem("v1.cs_test_abc.xyz", defaults: defaults, publicKey: testKey))
        #expect(!SupporterStatus.isSupporter(defaults: defaults))
        #expect(SupporterStatus.redeem(Self.vector.code + " ", defaults: defaults, publicKey: testKey))
        #expect(SupporterStatus.isSupporter(defaults: defaults))
    }

    /// A code proves a Stripe donation, which the App Store tip history knows
    /// nothing about: reconciling must not take it away.
    @Test func aRedeemedCodeSurvivesTipReconciliation() {
        let defaults = emptyDefaults()
        #expect(SupporterStatus.redeem(Self.vector.code, defaults: defaults, publicKey: testKey))
        SupporterStatus.reconcile(tipRefunds: [true], defaults: defaults)
        #expect(SupporterStatus.isSupporter(defaults: defaults))
    }

    // Reconciling with the App Store tip history (one Bool per tip
    // transaction: was it refunded?).

    @Test func refundingEveryTipEndsSupport() {
        let defaults = emptyDefaults()
        defaults.set(true, forKey: SupporterStatus.defaultsKey)
        SupporterStatus.reconcile(tipRefunds: [true], defaults: defaults)
        #expect(!SupporterStatus.isSupporter(defaults: defaults))
    }

    @Test func oneTipStillPaidKeepsSupport() {
        let defaults = emptyDefaults()
        defaults.set(true, forKey: SupporterStatus.defaultsKey)
        SupporterStatus.reconcile(tipRefunds: [true, false], defaults: defaults)
        #expect(SupporterStatus.isSupporter(defaults: defaults))
    }

    @Test func aPaidTipRestoresSupport() {
        let defaults = emptyDefaults()
        SupporterStatus.reconcile(tipRefunds: [false], defaults: defaults)
        #expect(SupporterStatus.isSupporter(defaults: defaults))
    }

    /// No history proves nothing (offline, or a Developer ID donation that
    /// never went through the App Store), so it must not end support.
    @Test(arguments: [true, false])
    func noTipHistoryChangesNothing(wasSupporter: Bool) {
        let defaults = emptyDefaults()
        defaults.set(wasSupporter, forKey: SupporterStatus.defaultsKey)
        SupporterStatus.reconcile(tipRefunds: [], defaults: defaults)
        #expect(SupporterStatus.isSupporter(defaults: defaults) == wasSupporter)
    }

    @Test(arguments: ["photobooks://other", "https://donated", "otherapp://donated"])
    func otherLinksChangeNothing(link: String) {
        let defaults = emptyDefaults()
        #expect(!SupporterStatus.handle(URL(string: link)!, defaults: defaults, publicKey: testKey))
        #expect(!SupporterStatus.isSupporter(defaults: defaults))
    }
}
