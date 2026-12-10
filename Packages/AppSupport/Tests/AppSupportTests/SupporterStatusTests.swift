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

    @Test func donationDeepLinkMakesASupporter() {
        let defaults = emptyDefaults()
        #expect(SupporterStatus.handle(URL(string: "photobooks://donated")!, defaults: defaults))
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
        #expect(!SupporterStatus.handle(URL(string: link)!, defaults: defaults))
        #expect(!SupporterStatus.isSupporter(defaults: defaults))
    }
}
