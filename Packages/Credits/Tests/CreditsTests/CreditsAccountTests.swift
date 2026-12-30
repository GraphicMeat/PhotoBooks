import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import Credits

/// A clock the test moves by hand.
private final class TestClock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_797_500_000))
    var now: Date { date.withLock { $0 } }
    func advance(days: Double) { date.withLock { $0 += days * 24 * 3600 } }
}

/// One fake server, wallet store and folders; each `account()` is a new
/// `CreditsAccount` on the same disk, like an app relaunch.
@MainActor
private final class Harness {
    let clock: TestClock
    let server: FakeCreditsServer
    let wallets = InMemoryWalletStore()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("CreditsAccountTests-\(UUID().uuidString)")
    var directory: URL { root.appendingPathComponent("state") }
    var archiveDirectory: URL { root.appendingPathComponent("archive") }
    var archive: UnlockArchive { UnlockArchive(directory: archiveDirectory) }

    init(signingKey: Data = FakeCreditsServer.testPrivateKey) {
        let clock = TestClock()
        self.clock = clock
        server = FakeCreditsServer(signingKey: signingKey, now: { clock.now })
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func account(_ kind: StoreKind = .appStore, accepted: Set<CreditsEnvironment> = [.production],
                 directory: URL? = nil, archive: UnlockArchive? = nil,
                 storefront: (any Storefront)? = nil) -> CreditsAccount {
        let clock = clock
        return CreditsAccount(
            api: server, storefront: storefront ?? FakeStorefront(server: server, kind: kind), wallets: wallets,
            archive: archive ?? self.archive,
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: accepted),
            directory: directory ?? self.directory, now: { clock.now })
    }

    /// A new account with a wallet holding `books` credits.
    func account(books: Int, _ kind: StoreKind = .appStore) async throws -> CreditsAccount {
        if kind == .direct {
            // The sideload build makes its wallet only when a purchase starts.
            let grant = try await server.createWallet()
            try wallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment))
        }
        let account = account(kind)
        await account.refresh()
        let walletID = try #require(account.account?.walletID)
        if books > 0 {
            for _ in 0..<books { await server.credit(.books1, walletID: walletID) }
            await account.refresh()
        }
        return account
    }

    /// Another build on this Mac: its own wallet store, the same server,
    /// receipts and clock.
    func otherBuild(_ kind: StoreKind, wallets: InMemoryWalletStore, directory: URL) -> CreditsAccount {
        let clock = clock
        return CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: kind), wallets: wallets, archive: archive,
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: directory, now: { clock.now })
    }

    /// A new wallet on the server with `books` credits, as a store would hold it.
    func newWallet(books: Int) async throws -> Wallet {
        let grant = try await server.createWallet()
        for _ in 0..<books { await server.credit(.books1, walletID: grant.walletID) }
        return Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment)
    }

    func walletID() throws -> String {
        try #require(try wallets.wallet(in: .production)).walletID
    }

    func booksLeft() async throws -> Int? {
        await server.booksLeft(walletID: try walletID())
    }
}

/// Waits, at most about two seconds, until the server received a call.
private func waitForRequest(_ call: FakeCreditsServer.Call, on server: FakeCreditsServer) async throws {
    for _ in 0..<2000 {
        if await server.count(call) > 0 { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("\(call) never reached the server")
}

/// `count` distinct photos with dates, IDs `<prefix>0`, `<prefix>1`, …
private func photos(_ count: Int, _ prefix: String = "p", from start: Int = 0) -> [PhotoFingerprint] {
    (start..<start + count).map {
        PhotoFingerprint(id: "\(prefix)\($0)", capturedAt: Int64(1_700_000_000_000 + $0 * 1000) + (prefix == "p" ? 0 : 500),
                         width: 4000, height: 3000)
    }
}

@MainActor
@Suite struct CreditsAccountTests {
    // MARK: - Spending

    @Test func unlockWithThreeCreditsLeavesTwoAndUnlocksTheBook() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        let placed = photos(10)

        let record = try await account.unlock(placed: placed)

        #expect(account.account?.booksLeft == 2)
        #expect(try await h.booksLeft() == 2)
        #expect(record.baseline == placed)
        #expect(ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]).isValid(record))
        #expect(account.entitlement(placed: placed, records: [record]) == .unlocked(newPhotos: 0))
        // The archive copy alone is enough.
        #expect(account.entitlement(placed: placed, records: []) == .unlocked(newPhotos: 0))
        #expect(h.archive.records() == [record])
    }

    @Test func aLostReplyIsRetriedByANewAccountWithTheSameRequest() async throws {
        let h = Harness()
        let first = try await h.account(books: 3)
        let placed = photos(10)
        await h.server.fail(.unlock, .after(.unreachable))

        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: placed) }
        #expect(try await h.booksLeft() == 2)

        let relaunched = h.account()
        let record = try await relaunched.unlock(placed: placed)

        let ids = await h.server.unlockRequestIDs
        #expect(ids.count == 2)
        #expect(Set(ids).count == 1)
        #expect(try await h.booksLeft() == 2)
        #expect(relaunched.entitlement(placed: placed, records: [record]) == .unlocked(newPhotos: 0))
    }

    @Test func aLostReplyThenOneChangedPhotoStillCostsOneCredit() async throws {
        let h = Harness()
        let first = try await h.account(books: 3)
        let placed = photos(10)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: placed) }

        var changed = placed
        changed[0] = PhotoFingerprint(id: "other", capturedAt: nil, width: 10, height: 10)
        let record = try await h.account().unlock(placed: changed)

        let ids = await h.server.unlockRequestIDs
        #expect(Set(ids).count == 1)
        #expect(try await h.booksLeft() == 2)
        // The receipt is for what was paid for, and still covers the book.
        #expect(record.baseline == placed)
        #expect(h.account().entitlement(placed: changed, records: [record]) == .unlocked(newPhotos: 1))
    }

    @Test func twoSimultaneousUnlocksForOneBookSendOneRequest() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        let placed = photos(10)
        await h.server.pause(.unlock)

        async let a = account.unlock(placed: placed)
        async let b = account.unlock(placed: placed)
        while await h.server.count(.unlock) == 0 { await Task.yield() }
        for _ in 0..<100 { await Task.yield() }
        await h.server.resume(.unlock)
        let (first, second) = try await (a, b)

        #expect(first == second)
        #expect(await h.server.count(.unlock) == 1)
        #expect(try await h.booksLeft() == 2)
    }

    @Test func anEmptyBookThrowsWithoutCallingTheServer() async throws {
        let h = Harness()
        let account = h.account()

        await #expect(throws: UnlockError.emptyBook) { try await account.unlock(placed: []) }

        #expect(await h.server.requests.isEmpty)
    }

    @Test func aReceiptSignedByAnotherKeyIsNotStored() async throws {
        let h = Harness(signingKey: Curve25519.Signing.PrivateKey().rawRepresentation)
        let account = try await h.account(books: 3)
        let placed = photos(10)

        await #expect(throws: UnlockError.invalidReceipt) { try await account.unlock(placed: placed) }
        #expect(h.archive.records().isEmpty)
        #expect(account.entitlement(placed: placed, records: []) == .locked(newPhotos: 10, placed: 10, wasPaid: false))

        // The request is kept: trying again resends it and costs nothing more.
        await #expect(throws: UnlockError.invalidReceipt) { try await account.unlock(placed: placed) }
        #expect(Set(await h.server.unlockRequestIDs).count == 1)
        #expect(try await h.booksLeft() == 2)
    }

    // MARK: - Offline

    @Test func serverDownKeepsPaidBooksAndValidPassesWorking() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        let paid = photos(5)
        let record = try await account.unlock(placed: paid)
        await h.server.setOffline(true)
        await account.refresh()

        #expect(account.isUnreachable)
        #expect(account.account?.booksLeft == 0)
        #expect(account.entitlement(placed: paid, records: [record]) == .unlocked(newPhotos: 0))
        #expect(h.account().entitlement(placed: paid, records: [record]) == .unlocked(newPhotos: 0))
    }

    @Test func aValidPassGivesUnlimitedOfflineAndAnExpiredOneDoesNot() async throws {
        let h = Harness()
        let account = try await h.account(books: 0)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()
        await h.server.setOffline(true)
        await account.refresh()
        let book = photos(4)

        #expect(account.isUnreachable)
        #expect(account.entitlement(placed: book, records: []) == .unlimited)
        #expect(h.account().entitlement(placed: book, records: []) == .unlimited)

        h.clock.advance(days: 31)
        #expect(account.entitlement(placed: book, records: []) == .locked(newPhotos: 4, placed: 4, wasPaid: false))
    }

    // MARK: - Lifetime unlocks

    /// The account is read first: a lifetime refunded since the last
    /// refresh sends nothing, offline sends nothing.
    @Test func aLifetimeUnlockIsSentOnlyWhenTheAccountJustReadIsUnlimited() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()

        await h.server.setOffline(true)
        #expect(try await account.unlockWithLifetime(placed: photos(5)) == nil)
        await h.server.setOffline(false)
        await h.server.setUnlimited(nil, walletID: try h.walletID())
        #expect(account.entitlement(placed: photos(5), records: []) == .unlimited)
        #expect(try await account.unlockWithLifetime(placed: photos(5)) == nil)

        #expect(await h.server.count(.unlock) == 0)
        #expect(try await h.booksLeft() == 1)
        #expect(!account.hasPendingUnlock(for: photos(5)))
    }

    /// A lost reply leaves nothing that asks to finish paying, before or
    /// after a relaunch.
    @Test func aLifetimeUnlockIsNeverSaved() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await h.server.fail(.unlock, .after(.unreachable))

        await #expect(throws: CreditsError.unreachable) { try await account.unlockWithLifetime(placed: photos(5)) }

        #expect(await h.server.count(.unlock) == 1)
        #expect(!account.hasPendingUnlock(for: photos(5)))
        #expect(!h.account().hasPendingUnlock(for: photos(5)))
        let saved = (try? FileManager.default.contentsOfDirectory(
            atPath: h.directory.appendingPathComponent("pending-unlocks").path)) ?? []
        #expect(saved.isEmpty)
        // It cost nothing; the next try gets the receipt.
        let record = try #require(try await account.unlockWithLifetime(placed: photos(5)))
        #expect(account.entitlement(placed: photos(5), records: [record]) == .unlimited)
        #expect(try await h.booksLeft() == 1)
    }

    @Test func unreachableIsClearedByTheNextSuccessAndTheAccountStaysVisible() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        let updated = account.updatedAt
        await h.server.setOffline(true)
        await account.refresh()
        #expect(account.isUnreachable)
        #expect(account.account?.booksLeft == 3)
        #expect(account.updatedAt == updated)

        #expect(account.refreshError == .unreachable)

        await h.server.setOffline(false)
        await account.refresh()
        #expect(!account.isUnreachable)
        #expect(account.refreshError == nil)
    }

    @Test(arguments: [
        (CreditsError.server("rate_limited"), true), (.server("not_configured"), true), (.unreachable, true),
        (.server("unauthorized"), false), (.server("environment_mismatch"), false)
    ])
    func refreshErrorsSayWhetherTheServerWasReached(_ error: CreditsError, _ unreachable: Bool) async throws {
        let h = Harness()
        let account = try await h.account(books: 1, .direct)
        await h.server.fail(.account, .before(error))

        await account.refresh()

        #expect(account.isUnreachable == unreachable)
        #expect(account.refreshError == error)
        #expect(account.account?.booksLeft == 1)
    }

    @Test func aStorefrontThatCannotGetAWalletFollowsTheSameRule() async throws {
        let h = Harness()
        await h.server.fail(.appleWallet, .before(.server("not_verified")))
        let account = h.account()
        await account.refresh()
        #expect(!account.isUnreachable)
        #expect(account.refreshError == .server("not_verified"))

        await h.server.fail(.appleWallet, .before(.unreachable))
        await account.refresh()
        #expect(account.isUnreachable)
        #expect(account.refreshError == .unreachable)
    }

    @Test func theCachedAccountShowsOfflineAndHoldsNoSecretOrPass() async throws {
        let h = Harness()
        let account = try await h.account(books: 2)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()
        let wallet = try #require(try h.wallets.wallet(in: .production))
        let pass = try #require(account.account?.pass)
        #expect(wallet.pass == pass)

        let files = try FileManager.default.subpathsOfDirectory(atPath: h.directory.path)
        for file in files {
            let text = (try? String(contentsOf: h.directory.appendingPathComponent(file), encoding: .utf8)) ?? ""
            #expect(!text.contains(wallet.secret))
            #expect(!text.contains(pass))
        }

        await h.server.setOffline(true)
        let relaunched = h.account()
        #expect(relaunched.account?.booksLeft == 2)
        #expect(relaunched.account?.unlimited == .lifetime)
        #expect(relaunched.updatedAt == account.updatedAt)
    }

    // MARK: - Late replies

    /// `accept(_:)` swaps the wallet without a newer request (TestFlight
    /// learns it runs in sandbox): a reply to a request sent with the
    /// previous wallet is dropped for its wallet alone, not for its order.
    @Test func aLateReplyForAReplacedWalletChangesNothing() async throws {
        let h = Harness()
        let production = try await h.newWallet(books: 3)
        let sandbox = Wallet(walletID: "sandbox-wallet", secret: "sandbox-secret", environment: .sandbox)
        try h.wallets.save(production)
        try h.wallets.save(sandbox)
        let account = h.account()
        await h.server.holdReply(.account)

        async let slow: Void = account.refresh()
        try await waitForRequest(.account, on: h.server)
        account.accept([.sandbox])
        #expect(account.account == nil)
        await h.server.releaseReply(.account)
        await slow

        #expect(account.account == nil)
        #expect(account.updatedAt == nil)
        #expect(try h.wallets.wallet(in: .sandbox) == sandbox)
        #expect(try h.wallets.wallet(in: .production) == production)
        #expect(await h.server.count(.account) == 1)
    }

    @Test func aRefreshThatStartedBeforeAnUnlockCannotBringBackTheOldBalance() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        await h.server.holdReply(.account)
        let before = await h.server.count(.account)

        async let slow: Void = account.refresh()
        while await h.server.count(.account) == before { await Task.yield() }
        _ = try await account.unlock(placed: photos(5))
        #expect(account.account?.booksLeft == 2)
        await h.server.releaseReply(.account)
        await slow

        #expect(account.account?.booksLeft == 2)
        #expect(!account.isUnreachable)
    }

    @Test func aPurchaseOvertakenByARefreshEndsWithTheNewBalance() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        await h.server.pause(.submitAppleTransaction)

        async let bought = account.buy(.books3)
        while await h.server.count(.submitAppleTransaction) == 0 { await Task.yield() }
        await account.refresh()
        #expect(account.account?.booksLeft == 1)
        await h.server.resume(.submitAppleTransaction)
        _ = try await bought

        #expect(account.account?.booksLeft == 4)
        #expect(!account.paymentPending)
    }

    @Test func aPurchaseWhoseExtraReadFailsStillShowsThePayment() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        await h.server.pause(.submitAppleTransaction)

        async let bought = account.buy(.books3)
        while await h.server.count(.submitAppleTransaction) == 0 { await Task.yield() }
        await account.refresh()
        await h.server.fail(.account, .before(.unreachable))
        await h.server.resume(.submitAppleTransaction)
        let url = try await bought

        #expect(url == nil)
        #expect(account.account?.booksLeft == 1)
        #expect(account.paymentPending)

        await account.refresh()
        #expect(account.account?.booksLeft == 4)
        #expect(!account.paymentPending)
    }

    @Test func anUnlockOvertakenByARefreshEndsWithTheLowerBalance() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        await h.server.pause(.unlock)

        async let unlocked = account.unlock(placed: photos(5))
        while await h.server.count(.unlock) == 0 { await Task.yield() }
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        await h.server.resume(.unlock)
        _ = try await unlocked

        #expect(account.account?.booksLeft == 2)
    }

    @Test func paidAfterTheCreditsAlreadyArrivedLeavesNothingPending() async throws {
        let h = Harness()
        let account = h.account(storefront: ScriptedStorefront(server: h.server, result: .paid(transactionID: nil), waitsOnOffers: true))
        await account.refresh()
        await h.server.pause(.offers)

        async let bought = account.buy(.books3)
        while await h.server.count(.offers) == 0 { await Task.yield() }
        await h.server.credit(.books3, walletID: try h.walletID())
        await account.refresh()
        await h.server.resume(.offers)
        _ = try await bought

        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
    }

    // MARK: - Speed

    @Test func entitlementChecksEachReceiptOnce() async throws {
        let h = Harness()
        let first = try await h.account(books: 2)
        let record = try await first.unlock(placed: photos(5))
        _ = try await first.unlock(placed: photos(5, "n"))

        let account = h.account()
        _ = account.entitlement(placed: photos(5), records: [record])
        let checked = account.receiptVerifications
        #expect(checked == 1)
        for _ in 0..<20 {
            _ = account.entitlement(placed: photos(5), records: [record])
            _ = account.entitlement(placed: photos(5, "n"), records: [record])
        }
        #expect(account.receiptVerifications == checked)
        #expect(account.entitlement(placed: photos(5, "n"), records: []) == .unlocked(newPhotos: 0))
    }

    // MARK: - Entitlement

    @Test func sixOfTenNewPhotosLocksAPaidBook() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        let record = try await account.unlock(placed: photos(10))
        let placed = Array(photos(10).prefix(4)) + photos(6, "n")

        let expected = BookEntitlement.locked(newPhotos: 6, placed: 10, wasPaid: true)
        #expect(account.entitlement(placed: placed, records: [record]) == expected)
        #expect(account.entitlement(placed: placed, records: []) == expected)
        #expect(account.entitlement(placed: Array(photos(10).prefix(5)) + photos(5, "n"), records: [])
            == .unlocked(newPhotos: 5))
    }

    @Test func anArchiveReceiptCountsAsPaidOnlyWhenItSharesAPhoto() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        let record = try await account.unlock(placed: photos(10))
        let unrelated = photos(5, "n")

        #expect(account.entitlement(placed: unrelated, records: []) == .locked(newPhotos: 5, placed: 5, wasPaid: false))
        // The book's own receipts always count.
        #expect(account.entitlement(placed: unrelated, records: [record])
            == .locked(newPhotos: 5, placed: 5, wasPaid: true))
    }

    @Test func aBookWithNoPlacedPhotosIsNeverUnlocked() async throws {
        let h = Harness()
        let account = try await h.account(books: 1)
        let record = try await account.unlock(placed: photos(3))

        #expect(account.entitlement(placed: [], records: [record]) == .locked(newPhotos: 0, placed: 0, wasPaid: true))
        #expect(account.entitlement(placed: [], records: []) == .locked(newPhotos: 0, placed: 0, wasPaid: false))
    }

    @Test func theLowestNewPhotoCountWins() async throws {
        let h = Harness()
        let account = try await h.account(books: 2)
        let older = try await account.unlock(placed: photos(10))
        // 6 of 10 new: a book of its own, so it costs the second credit.
        let newer = try await account.unlock(placed: Array(photos(10).prefix(4)) + photos(6, "n"))
        #expect(newer != older)
        let placed = Array(photos(10).prefix(6)) + photos(4, "n")

        // 4 new against the first baseline, 2 against the second.
        #expect(account.entitlement(placed: placed, records: [older, newer]) == .unlocked(newPhotos: 2))
        #expect(account.entitlement(placed: placed, records: []) == .unlocked(newPhotos: 2))
    }

    // MARK: - Pending requests

    @Test(arguments: [
        CreditsError.unreachable, .server("rate_limited"), .server("not_configured"), .server("unauthorized")
    ])
    func aRequestIsKeptAfterAFailureThatMightHaveApplied(_ error: CreditsError) async throws {
        let h = Harness()
        let account = try await h.account(books: 3, .direct)
        await h.server.fail(.unlock, .before(error))
        await #expect(throws: error) { try await account.unlock(placed: photos(5)) }

        _ = try await account.unlock(placed: photos(5))

        let ids = await h.server.unlockRequestIDs
        #expect(ids.count == 2)
        #expect(Set(ids).count == 1)
        #expect(try await h.booksLeft() == 2)
    }

    @Test func aRequestIsDroppedAfterADefiniteRefusal() async throws {
        let h = Harness()
        let account = try await h.account(books: 0)
        await #expect(throws: CreditsError.server("no_credits")) { try await account.unlock(placed: photos(5)) }

        await h.server.credit(.books1, walletID: try h.walletID())
        _ = try await account.unlock(placed: photos(5))

        #expect(Set(await h.server.unlockRequestIDs).count == 2)
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: h.directory.appendingPathComponent("pending-unlocks").path).isEmpty)
    }

    @Test(arguments: ["not_verified", "environment_mismatch"])
    func aFailedWalletRenewalKeepsTheRequest(_ code: String) async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await account.unlock(placed: photos(5)) }
        // The lost attempt was applied. Now the secret stops working and the
        // wallet cannot be obtained again.
        await h.server.revokeSecrets(walletID: try h.walletID())
        await h.server.fail(.appleWallet, .before(.server(code)))
        await #expect(throws: CreditsError.server(code)) { try await account.unlock(placed: photos(5)) }

        _ = try await account.unlock(placed: photos(5))

        #expect(Set(await h.server.unlockRequestIDs).count == 1)
        #expect(try await h.booksLeft() == 2)
    }

    @Test func aLostUnlockIsFoundAgainAfterARestart() async throws {
        let h = Harness()
        let first = try await h.account(books: 1)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: photos(5)) }

        let relaunched = h.account()
        await relaunched.refresh()
        #expect(relaunched.account?.booksLeft == 0)
        #expect(relaunched.hasPendingUnlock(for: photos(5)))
        #expect(!relaunched.hasPendingUnlock(for: photos(5, "n")))
        #expect(await h.server.count(.unlock) == 1)

        let record = try await relaunched.unlock(placed: photos(5))

        #expect(relaunched.entitlement(placed: photos(5), records: [record]) == .unlocked(newPhotos: 0))
        #expect(relaunched.account?.booksLeft == 0)
        #expect(!relaunched.hasPendingUnlock(for: photos(5)))
    }

    @Test func aRequestThatNeverArrivedWithNoCreditsEndsInNoCredits() async throws {
        let h = Harness()
        let first = try await h.account(books: 0)
        await h.server.fail(.unlock, .before(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: photos(5)) }

        let relaunched = h.account()
        await #expect(throws: CreditsError.server("no_credits")) { try await relaunched.unlock(placed: photos(5)) }

        #expect(!relaunched.hasPendingUnlock(for: photos(5)))
    }

    @Test func aRequestUsedByAnotherWalletIsReplacedOnce() async throws {
        let h = Harness()
        let first = try await h.account(books: 1)
        let walletA = try h.walletID()
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: photos(5)) }
        // The device now holds another wallet with credits.
        let b = try await h.server.createWallet()
        for _ in 0..<3 { await h.server.credit(.books1, walletID: b.walletID) }
        try h.wallets.save(Wallet(walletID: b.walletID, secret: b.secret, environment: .production))

        let account = h.account()
        let record = try await account.unlock(placed: photos(5))

        #expect(record.baseline == photos(5))
        #expect(await h.server.booksLeft(walletID: b.walletID) == 2)
        #expect(await h.server.booksLeft(walletID: walletA) == 0)
        #expect(Set(await h.server.unlockRequestIDs).count == 2)
        #expect(!account.hasPendingUnlock(for: photos(5)))
    }

    // MARK: - Builds on one Mac

    @Test func eachBuildKeepsItsStateInAFolderNamedLikeItsKeychainService() {
        let base = URL(fileURLWithPath: "/Credits", isDirectory: true)
        for (store, debug, name) in [(StoreKind.appStore, false, "appstore"), (.appStore, true, "appstore.debug"),
                                     (.direct, false, "direct"), (.direct, true, "direct.debug")] {
            let folder = CreditsAccount.stateDirectory(in: base, store: store, debug: debug)
            #expect(folder == base.appendingPathComponent(name, isDirectory: true))
            #expect(KeychainWalletStore.service(store: store, debug: debug) == "com.graphicMeat.PhotoBooks.credits.\(name)")
        }
    }

    /// Both Mac builds share one container. An unlock whose reply was lost
    /// in the App Store build is never offered or sent by the sideload
    /// build, which has its own wallet: that would spend a second credit.
    @Test func anUnfinishedUnlockOfOneBuildIsNeverFinishedByTheOther() async throws {
        let h = Harness()
        let base = h.root.appendingPathComponent("Credits")
        let appStoreState = CreditsAccount.stateDirectory(in: base, store: .appStore, debug: false)
        let appStore = h.account(directory: appStoreState)
        await appStore.refresh()
        let walletA = try h.walletID()
        await h.server.credit(.books1, walletID: walletA)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await appStore.unlock(placed: photos(5)) }
        let lost = try #require(await h.server.unlockRequestIDs.last)

        let walletB = try await h.newWallet(books: 3)
        let direct = h.otherBuild(.direct, wallets: InMemoryWalletStore([walletB]),
                                  directory: CreditsAccount.stateDirectory(in: base, store: .direct, debug: false))
        await direct.refresh()
        #expect(!direct.hasPendingUnlock(for: photos(5)))
        _ = try await direct.unlock(placed: photos(5))

        let ids = await h.server.unlockRequestIDs
        #expect(ids.count == 2)
        #expect(ids.last != lost)
        #expect(await h.server.booksLeft(walletID: walletB.walletID) == 2)
        #expect(await h.server.booksLeft(walletID: walletA) == 0)
        // The App Store build still holds its own request.
        #expect(h.account(directory: appStoreState).hasPendingUnlock(for: photos(5)))
    }

    /// A request saved for another wallet, in the same folder: never
    /// offered as unfinished and never sent with this wallet.
    @Test func aSavedRequestOfAnotherWalletIsNeitherOfferedNorSent() async throws {
        let h = Harness()
        let first = try await h.account(books: 1)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await first.unlock(placed: photos(5)) }

        let walletB = try await h.newWallet(books: 3)
        let other = h.otherBuild(.direct, wallets: InMemoryWalletStore([walletB]), directory: h.directory)
        await other.refresh()
        #expect(!other.hasPendingUnlock(for: photos(5)))
        _ = try await other.unlock(placed: photos(5))

        // One request each: the first wallet's was never sent again.
        #expect(await h.server.unlockRequestIDs.count == 2)
        #expect(await h.server.booksLeft(walletID: walletB.walletID) == 2)
        #expect(h.account().hasPendingUnlock(for: photos(5)))
    }

    /// A build without a wallet, or with another one, never shows the
    /// balance another wallet left in the cache.
    @Test func aCachedAccountOfAnotherWalletIsNotShown() async throws {
        let h = Harness()
        _ = try await h.account(books: 3)

        let withoutWallet = h.otherBuild(.direct, wallets: InMemoryWalletStore(), directory: h.directory)
        #expect(withoutWallet.account == nil)
        await withoutWallet.refresh()
        #expect(withoutWallet.account == nil)
        #expect(await h.server.count(.createWallet) == 0)

        let walletB = try await h.newWallet(books: 1)
        await h.server.setOffline(true)
        let withOtherWallet = h.otherBuild(.direct, wallets: InMemoryWalletStore([walletB]), directory: h.directory)
        #expect(withOtherWallet.account == nil)
        await withOtherWallet.refresh()
        #expect(withOtherWallet.account == nil)

        // The wallet the cache belongs to still sees it offline.
        #expect(h.account().account?.booksLeft == 3)
    }

    @Test func aFailedArchiveWriteStillReturnsTheRecordAndKeepsTheRequest() async throws {
        let h = Harness()
        let blocked = h.root.appendingPathComponent("archive-is-a-file")
        try FileManager.default.createDirectory(at: h.root, withIntermediateDirectories: true)
        try Data().write(to: blocked)
        _ = try await h.account(books: 3)
        let account = h.account(archive: UnlockArchive(directory: blocked))

        let record = try await account.unlock(placed: photos(5))
        #expect(record.baseline == photos(5))

        _ = try await account.unlock(placed: photos(5))
        let ids = await h.server.unlockRequestIDs
        #expect(ids.count == 2)
        #expect(Set(ids).count == 1)
        #expect(try await h.booksLeft() == 2)
    }

    @Test func aRequestThatCannotBeSavedIsNeverSent() async throws {
        let h = Harness()
        _ = try await h.account(books: 3)
        let blocked = h.root.appendingPathComponent("state-is-a-file")
        try Data().write(to: blocked)
        let account = h.account(directory: blocked)

        await #expect(throws: (any Error).self) { try await account.unlock(placed: photos(5)) }

        #expect(await h.server.count(.unlock) == 0)
        #expect(try await h.booksLeft() == 3)
    }

    @Test func refreshNeverResendsAPendingRequest() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        await h.server.fail(.unlock, .before(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await account.unlock(placed: photos(5)) }

        await account.refresh()
        await h.account().refresh()

        #expect(await h.server.count(.unlock) == 1)
        #expect(try await h.booksLeft() == 3)
    }

    @Test func anAlreadyArchivedBookIsNotChargedAgain() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        let first = try await account.unlock(placed: photos(10))
        var changed = photos(10)
        changed[0] = PhotoFingerprint(id: "other", capturedAt: nil, width: 10, height: 10)

        let second = try await account.unlock(placed: changed)

        #expect(second == first)
        #expect(try await h.booksLeft() == 2)
    }

    // MARK: - Wallet

    @Test func refreshAndBuyAtOnceCreateOneWallet() async throws {
        let h = Harness()
        let account = h.account(.direct)

        async let refreshed: Void = account.refresh()
        async let bought = account.buy(.books3)
        _ = await refreshed
        let url = try await bought

        #expect(await h.server.count(.createWallet) == 1)
        #expect(url != nil)
        // Opening the checkout page is not a payment.
        #expect(!account.paymentPending)
    }

    @Test(arguments: [BuyResult.pending, .openURL(URL(string: "https://checkout.invalid/x")!), .cancelled])
    func onlyAPaymentSetsPaymentPending(_ result: BuyResult) async throws {
        let h = Harness()
        let account = h.account(storefront: ScriptedStorefront(server: h.server, result: result))
        _ = try await account.buy(.books3)
        #expect(!account.paymentPending)
    }

    @Test func aPurchaseIsNeverRetried() async throws {
        let h = Harness()
        let store = CountingStorefront(server: h.server)
        let account = h.account(storefront: store)
        await account.refresh()

        await #expect(throws: CreditsError.server("unauthorized")) { try await account.buy(.books3) }

        #expect(store.purchases == 1)
        #expect(await h.server.count(.appleWallet) == 1)
    }

    @Test func paymentPendingClearsWhenCreditsArrive() async throws {
        let h = Harness()
        let account = h.account(storefront: ScriptedStorefront(server: h.server, result: .paid(transactionID: nil)))
        await account.refresh()
        _ = try await account.buy(.books3)
        #expect(account.paymentPending)
        await account.refresh()
        #expect(account.paymentPending)

        await h.server.credit(.books3, walletID: try h.walletID())
        await account.refresh()
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 3)
    }

    @Test func anAppStorePurchaseIsCreditedAtOnce() async throws {
        let h = Harness()
        let account = h.account(.appStore)

        let url = try await account.buy(.books10)

        #expect(url == nil)
        #expect(account.account?.booksLeft == 10)
        #expect(!account.paymentPending)
    }

    @Test func appStoreObtainsTheWalletAgainOnceWhenUnauthorized() async throws {
        let h = Harness()
        let account = try await h.account(books: 3)
        let before = try #require(try h.wallets.wallet(in: .production))
        await h.server.revokeSecrets(walletID: before.walletID)

        await account.refresh()

        #expect(!account.isUnreachable)
        #expect(await h.server.count(.appleWallet) == 2)
        let after = try #require(try h.wallets.wallet(in: .production))
        #expect(after.walletID == before.walletID)
        #expect(after.secret != before.secret)
        #expect(account.account?.booksLeft == 3)
    }

    @Test func appStoreNeverLoopsOnUnauthorized() async throws {
        let h = Harness()
        let account = try await h.account(books: 0)
        let accountCalls = await h.server.count(.account)
        await h.server.fail(.account, .before(.server("unauthorized")))
        await h.server.fail(.account, .before(.server("unauthorized")))

        await account.refresh()

        #expect(!account.isUnreachable)
        #expect(account.refreshError == .server("unauthorized"))
        #expect(await h.server.count(.appleWallet) == 2)
        #expect(await h.server.count(.account) == accountCalls + 2)
    }

    @Test func theSideloadBuildKeepsItsWalletWhenUnauthorized() async throws {
        let h = Harness()
        let account = try await h.account(books: 3, .direct)
        let before = try #require(try h.wallets.wallet(in: .production))
        await h.server.revokeSecrets(walletID: before.walletID)

        await #expect(throws: CreditsError.server("unauthorized")) { try await account.restore() }
        await account.refresh()

        // A definite answer, not "connect to the internet".
        #expect(!account.isUnreachable)
        #expect(account.refreshError == .server("unauthorized"))
        #expect(account.account?.booksLeft == 3)
        #expect(await h.server.count(.createWallet) == 1)
        #expect(try h.wallets.wallet(in: .production) == before)
    }

    @Test func aProductionOnlyBuildIgnoresAStoredSandboxWallet() async throws {
        let h = Harness()
        try h.wallets.save(Wallet(walletID: "sandbox-wallet", secret: "sandbox-secret", environment: .sandbox))
        let account = h.account()

        await account.refresh()

        #expect(await h.server.count(.appleWallet) == 1)
        let production = try #require(try h.wallets.wallet(in: .production))
        #expect(account.account?.walletID == production.walletID)
        #expect(try h.wallets.wallet(in: .sandbox)?.walletID == "sandbox-wallet")
    }

    @Test func anUnreadableWalletStoreNeverLeadsToANewWallet() async throws {
        struct Unreadable: WalletStoring {
            func wallet(in environment: CreditsEnvironment) throws -> Wallet? { throw KeychainError(status: -25308) }
            func save(_ wallet: Wallet) throws { Issue.record("saved over the stored wallet") }
        }
        let h = Harness()
        let account = CreditsAccount(
            api: h.server, storefront: FakeStorefront(server: h.server, kind: .direct), wallets: Unreadable(),
            archive: h.archive, verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: h.directory)

        await account.refresh()
        await #expect(throws: KeychainError(status: -25308)) { try await account.buy(.books3) }

        #expect(account.isUnreachable)
        #expect(account.refreshError == .unreachable)
        #expect(await h.server.requests.isEmpty)
    }

    @Test func aNewWalletIDFromTheServerKeepsTheSecret() async throws {
        let h = Harness()
        let appStore = try await h.account(books: 2)
        let appStoreWallet = try #require(try h.wallets.wallet(in: .production))
        let otherStore = InMemoryWalletStore()
        let direct = CreditsAccount(
            api: h.server, storefront: FakeStorefront(server: h.server, kind: .direct), wallets: otherStore,
            archive: h.archive, verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: h.root.appendingPathComponent("direct"))
        _ = try await direct.buy(.books1)  // makes the sideload wallet
        let directWallet = try #require(try otherStore.wallet(in: .production))

        await h.server.move(directWallet.walletID, into: appStoreWallet.walletID)
        await direct.refresh()

        let moved = try #require(try otherStore.wallet(in: .production))
        #expect(moved.walletID == appStoreWallet.walletID)
        #expect(moved.secret == directWallet.secret)
        #expect(direct.account?.booksLeft == 2)
        _ = appStore
    }

    @Test func theFakeSignsWithTheFixtureTestKey() throws {
        let url = try #require(Bundle.module.url(forResource: "photobooks-unlock-vector", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        struct Vector: Decodable { let publicKey: String }
        let vector = try JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
        #expect(FakeCreditsServer.testPublicKey == SignedToken.data(base64URL: vector.publicKey))
        #expect(try Curve25519.Signing.PrivateKey(rawRepresentation: FakeCreditsServer.testPrivateKey)
            .publicKey.rawRepresentation == FakeCreditsServer.testPublicKey)
    }

    // MARK: - Books that cost more than one credit

    /// Spends every missing credit, as the book step does.
    private func pay(_ account: CreditsAccount, _ placed: [PhotoFingerprint], _ price: BookPrice) async throws {
        for credit in account.missingCredits(placed: placed, records: [], price: price) {
            _ = try await account.unlock(placed: placed, credit: credit)
        }
    }

    @Test(arguments: [(BookPrice.photoBook, 1), (.textBook, 2), (.customSize, 4)])
    func aBookCostsItsPriceOnce(_ price: BookPrice, _ cost: Int) async throws {
        let h = Harness()
        let account = try await h.account(books: 6)
        #expect(account.entitlement(placed: photos(5), records: [], price: price)
                == .locked(newPhotos: 5, placed: 5, wasPaid: false, creditsNeeded: cost))
        try await pay(account, photos(5), price)
        #expect(try await h.booksLeft() == 6 - cost)
        #expect(account.entitlement(placed: photos(5), records: [], price: price) == .unlocked(newPhotos: 0))
        #expect(h.account().entitlement(placed: photos(5), records: [], price: price) == .unlocked(newPhotos: 0))
        try await pay(account, photos(5), price)
        #expect(try await h.booksLeft() == 6 - cost)
    }

    @Test func aPaidBookThatGrowsCostsTheDifference() async throws {
        let h = Harness()
        let account = try await h.account(books: 6)
        try await pay(account, photos(5), .photoBook)
        #expect(account.entitlement(placed: photos(5), records: [], price: .textBook)
                == .locked(newPhotos: 0, placed: 5, wasPaid: false, creditsPaid: 1, creditsNeeded: 1))
        try await pay(account, photos(5), .textBook)
        #expect(try await h.booksLeft() == 4)
        #expect(account.entitlement(placed: photos(5), records: [], price: .customSize)
                == .locked(newPhotos: 0, placed: 5, wasPaid: false, creditsPaid: 2, creditsNeeded: 2))
        try await pay(account, photos(5), .customSize)
        #expect(try await h.booksLeft() == 2)
        // Smaller again: still paid.
        for price in [BookPrice.photoBook, .textBook, .customSize] {
            #expect(account.entitlement(placed: photos(5), records: [], price: price) == .unlocked(newPhotos: 0))
        }
    }

    @Test func lifetimePaysForPhotoBooksOnly() async throws {
        let h = Harness()
        let account = try await h.account(books: 6)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()
        #expect(account.entitlement(placed: photos(5), records: []) == .unlimited)
        _ = try await account.unlockWithLifetime(placed: photos(5))
        #expect(try await h.booksLeft() == 6)
        // The free receipt is no part of the price.
        #expect(account.entitlement(placed: photos(5), records: [], price: .textBook)
                == .locked(newPhotos: 0, placed: 5, wasPaid: false, creditsPaid: 0, creditsNeeded: 2))
        try await pay(account, photos(5), .textBook)
        #expect(try await h.booksLeft() == 4)
        #expect(account.entitlement(placed: photos(5), records: [], price: .textBook) == .unlocked(newPhotos: 0))
    }

    @Test func aGrownBookStaysPaidAfterBuyingLifetime() async throws {
        let h = Harness()
        let account = try await h.account(books: 2)
        try await pay(account, photos(5), .photoBook)
        try await pay(account, photos(5), .textBook)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()
        #expect(account.entitlement(placed: photos(5), records: [], price: .textBook) == .unlocked(newPhotos: 0))
    }

    @Test func aLostReplyOnASecondCreditIsNotPaidTwice() async throws {
        let h = Harness()
        let account = try await h.account(books: 4)
        _ = try await account.unlock(placed: photos(5), credit: 2)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await account.unlock(placed: photos(5), credit: 3) }
        try await pay(h.account(), photos(5), .customSize)
        #expect(try await h.booksLeft() == 0)
    }

    @Test(arguments: [(1, BookPrice.textBook, 2), (1, .customSize, 4), (2, .photoBook, 1)])
    func aLostReplyBeforeThePriceChangesIsPartOfTheNewPrice(_ credit: Int, _ price: BookPrice, _ total: Int) async throws {
        let h = Harness()
        let account = try await h.account(books: 6)
        await h.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await account.unlock(placed: photos(5), credit: credit) }
        try await pay(account, photos(5), price)
        #expect(try await h.booksLeft() == 6 - total)
        #expect(account.entitlement(placed: photos(5), records: [], price: price) == .unlocked(newPhotos: 0))
        #expect(!account.hasPendingUnlock(for: photos(5)))
    }

    /// A changed app could ask for credit 2 as if Lifetime covered it.
    @Test func aFreeReceiptNeverPaysForADearerBook() async throws {
        let h = Harness()
        let account = try await h.account(books: 0)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        await account.refresh()
        let secret = try #require(try h.wallets.wallet(in: .production)).secret
        var records: [UnlockRecord] = []
        for credit in [2, 3] {
            let digest = BookUnlockRule.digest(of: photos(5), credit: credit)
            let reply = try await h.server.unlock(requestID: UUID().uuidString, digest: digest, secret: secret)
            records.append(UnlockRecord(receipt: reply.receipt, baseline: photos(5)))
        }
        #expect(account.entitlement(placed: photos(5), records: records, price: .textBook)
                == .locked(newPhotos: 0, placed: 5, wasPaid: false, creditsPaid: 0, creditsNeeded: 2))
    }

    @Test func aPackBoughtWithLifetimeIsAwaited() async throws {
        let h = Harness()
        _ = try await h.account(books: 0, .direct)
        await h.server.setUnlimited(.lifetime, walletID: try h.walletID())
        let account = h.account(.direct, storefront: DirectStorefront(api: h.server) { _ in })
        await account.refresh()
        _ = try await account.buy(.books3)
        #expect(await account.purchasedLinkOpened())
        await h.server.credit(.books3, walletID: try h.walletID())
        await account.refresh()
        #expect(!account.paymentPending)
    }
}

/// Answers every purchase with one fixed result; wallets come from the fake.
private struct ScriptedStorefront: Storefront {
    let server: FakeCreditsServer
    let result: BuyResult
    /// Makes `buy` wait on the fake's `offers` call, so a test can pause it.
    var waitsOnOffers = false
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await server.appleWallet(appTransaction: "scripted") }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        if waitsOnOffers { _ = try await server.offers() }
        return result
    }
}

/// Counts purchases, then answers each one with `unauthorized`.
private final class CountingStorefront: Storefront {
    let server: FakeCreditsServer
    private let count = Mutex(0)
    init(server: FakeCreditsServer) { self.server = server }
    var purchases: Int { count.withLock { $0 } }
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await server.appleWallet(appTransaction: "counting") }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        count.withLock { $0 += 1 }
        throw CreditsError.server("unauthorized")
    }
}
