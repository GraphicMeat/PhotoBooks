import Foundation
import Synchronization
import Testing
@testable import Credits

/// Two devices on one fake server: an App Store one and a sideload one,
/// each with its own wallet store and folder.
@MainActor
private final class TwoDevices {
    let server = FakeCreditsServer()
    let appStoreWallets = InMemoryWalletStore()
    let directWallets = InMemoryWalletStore()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LinkingTests-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: root) }

    private func make(_ kind: StoreKind, wallets: any WalletStoring,
                      storefront: (any Storefront)? = nil, api: (any CreditsAPI)? = nil) -> CreditsAccount {
        CreditsAccount(
            api: api ?? server, storefront: storefront ?? FakeStorefront(server: server, kind: kind), wallets: wallets,
            archive: UnlockArchive(directory: root.appendingPathComponent("\(kind.rawValue)-archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("\(kind.rawValue)-state"))
    }

    func appStore(books: Int, storefront: (any Storefront)? = nil) async throws -> CreditsAccount {
        let account = make(.appStore, wallets: appStoreWallets, storefront: storefront)
        await account.refresh()
        let id = try #require(account.account?.walletID)
        for _ in 0..<books { await server.credit(.books1, walletID: id) }
        await account.refresh()
        return account
    }

    /// The sideload device started again: same wallet store and folders.
    func relaunchDirect() async -> CreditsAccount {
        let account = make(.direct, wallets: directWallets)
        await account.refresh()
        return account
    }

    /// Another sideload wallet with `books` credits, and its recovery code.
    func otherWallet(books: Int) async throws -> (walletID: String, code: String) {
        let other = try await server.createWallet()
        for _ in 0..<books { await server.credit(.books1, walletID: other.walletID) }
        return (other.walletID, await server.recoveryCode(walletID: other.walletID))
    }

    /// Waits until the server received `count` calls of this kind.
    func waitForRequest(_ call: FakeCreditsServer.Call, count: Int) async {
        for _ in 0..<2000 {
            if await server.count(call) >= count { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("\(call) never reached \(count)")
    }

    /// A sideload wallet with `books` credits; nil books: no wallet yet.
    /// `api` and `wallets` replace the fake server and the store for this account only.
    func direct(books: Int?, storefront: (any Storefront)? = nil, refresh: Bool = true,
                api: (any CreditsAPI)? = nil, wallets: (any WalletStoring)? = nil) async throws -> CreditsAccount {
        if let books {
            let grant = try await server.createWallet()
            try directWallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment))
            for _ in 0..<books { await server.credit(.books1, walletID: grant.walletID) }
        }
        let account = make(.direct, wallets: wallets ?? directWallets, storefront: storefront, api: api)
        if refresh { await account.refresh() }
        return account
    }
}

/// Tests here hold calls on the fake server: a broken rule fails within the
/// limit (and the fake's own `holdLimit`) instead of hanging the run.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LinkingTests {
    // MARK: - Link codes

    @Test func aLinkCodeComesFromTheServerWithItsExpiry() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 1)
        let code = try await appStore.createLinkCode()
        #expect(!code.code.isEmpty)
        #expect(code.expiresAt > Date())
        #expect(await devices.server.count(.createLinkCode) == 1)
    }

    @Test func linkingShowsTheJoinedBalance() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 3)
        let direct = try await devices.direct(books: 2)
        let code = try await appStore.createLinkCode()

        try await direct.link(code: code.code)
        #expect(direct.account?.booksLeft == 5)
        #expect(direct.account?.walletID == appStore.account?.walletID)
        // The secret stays, the wallet ID follows the survivor.
        #expect(try devices.directWallets.wallet(in: .production)?.walletID == appStore.account?.walletID)

        await appStore.refresh()
        #expect(appStore.account?.booksLeft == 5)
    }

    @Test func aWrongLinkCodeChangesNothing() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let before = direct.account

        await #expect(throws: CreditsError.server("invalid_code")) {
            try await direct.link(code: "WRONG-CODE")
        }
        #expect(direct.account == before)
    }

    // MARK: - Recovery

    @Test func aRecoveryCodeBringsTheBalanceToAMacWithoutOne() async throws {
        let devices = TwoDevices()
        let paid = try await devices.server.createWallet()
        await devices.server.credit(.books3, walletID: paid.walletID)
        let code = await devices.server.recoveryCode(walletID: paid.walletID)
        let direct = try await devices.direct(books: nil)

        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 3)
        #expect(try devices.directWallets.wallet(in: .production)?.walletID == paid.walletID)
    }

    @Test func aRecoveryCodeEndsTheRefusedWallet() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let walletID = try #require(direct.account?.walletID)
        await devices.server.revokeSecrets(walletID: walletID)
        await direct.refresh()
        #expect(direct.refreshError == .server("unauthorized"))

        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.refreshError == nil)
        #expect(direct.account?.booksLeft == 2)
    }

    @Test func aWrongRecoveryCodeChangesNothing() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let before = direct.account
        let wallet = try devices.directWallets.wallet(in: .production)

        await #expect(throws: CreditsError.server("invalid_code")) {
            try await direct.recover(code: "nope")
        }
        #expect(direct.account == before)
        #expect(try devices.directWallets.wallet(in: .production) == wallet)
    }

    /// This Mac's own balance is never replaced without asking: the other
    /// wallet is only adopted once the caller confirms, with the grant of
    /// the first call.
    @Test func anotherWalletAsksBeforeReplacingThisMacsBalance() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        let (other, code) = try await devices.otherWallet(books: 10)

        let asked = try #require(try await direct.recover(code: code).confirmation)
        #expect(asked.ownBalance == .books(2))
        #expect(direct.account?.booksLeft == 2)
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)

        #expect(try direct.confirmRecovery(asked) == .recovered)
        #expect(direct.account?.booksLeft == 10)
        #expect(try devices.directWallets.wallet(in: .production)?.walletID == other)
        // No second call: exactly the grant the user was asked about.
        #expect(await devices.server.count(.recoverWallet) == 1)
        // The old balance is still on the server, reachable with its own code.
        #expect(await devices.server.booksLeft(walletID: try #require(ownWallet).walletID) == 2)
    }

    @Test func keepingThisMacsBooksLeavesTheStoredSecret() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        let (_, code) = try await devices.otherWallet(books: 1)
        #expect(try await direct.recover(code: code).confirmation != nil)
        // Keeping is not confirming: nothing was stored.
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        await direct.refresh()
        #expect(direct.account?.booksLeft == 2)
    }

    @Test func lifetimeAsksWithItsOwnWords() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0)
        await devices.server.setUnlimited(.lifetime, walletID: try #require(direct.account?.walletID))
        await direct.refresh()
        let (_, code) = try await devices.otherWallet(books: 1)
        #expect(try await direct.recover(code: code).confirmation?.ownBalance == .lifetime)
    }

    /// a) A wallet is stored but its balance was never read here.
    @Test func aWalletWithoutAKnownBalanceAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0, refresh: false)
        #expect(direct.account == nil)
        let (_, code) = try await devices.otherWallet(books: 1)
        #expect(try await direct.recover(code: code).confirmation?.ownBalance == .unknown)
    }

    /// b) A website checkout was opened and its payment not counted yet.
    @Test func anOpenedCheckoutAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0)
        _ = try await direct.buy(.books3)
        let (_, code) = try await devices.otherWallet(books: 1)
        #expect(try await direct.recover(code: code).confirmation?.ownBalance == .unknown)
    }

    /// b) A payment on its way (paid, not counted).
    @Test func aPaymentOnItsWayAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0, storefront: DirectScripted(server: devices.server, result: .paid(transactionID: nil)))
        _ = try await direct.buy(.books3)
        #expect(direct.paymentPending)
        let (_, code) = try await devices.otherWallet(books: 1)
        let asked = try #require(try await direct.recover(code: code).confirmation)
        #expect(asked.ownBalance == .unknown)

        // After the switch, the old wallet's payment no longer shows.
        #expect(try direct.confirmRecovery(asked) == .recovered)
        #expect(!direct.paymentPending)
        #expect(direct.account?.booksLeft == 1)
    }

    /// b) A payment being sent, or refused.
    @Test func aPaymentBeingSentOrRefusedAsks() async throws {
        for result in [BuyResult.paidBeingSent(transactionID: 7),
                       .refused(.server("not_verified"), transactionID: 8)] {
            let devices = TwoDevices()
            let direct = try await devices.direct(books: 0, storefront: DirectScripted(server: devices.server, result: result))
            _ = try await direct.buy(.books1)
            let (_, code) = try await devices.otherWallet(books: 1)
            #expect(try await direct.recover(code: code).confirmation?.ownBalance == .unknown)
        }
    }

    /// c) An unlock that did not finish (its reply was lost).
    @Test func anUnfinishedUnlockAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 1)
        await devices.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await direct.unlock(placed: Self.photos) }
        #expect(direct.hasPendingUnlock(for: Self.photos))
        await direct.refresh()
        #expect(direct.account?.booksLeft == 0)
        let (_, code) = try await devices.otherWallet(books: 1)
        #expect(try await direct.recover(code: code).confirmation?.ownBalance == .unknown)
    }

    /// The same wallet never asks, even refused and with an unfinished unlock.
    @Test func theSameRefusedWalletWithAnUnfinishedUnlockRecoversAtOnce() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 1)
        let walletID = try #require(direct.account?.walletID)
        await devices.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await direct.unlock(placed: Self.photos) }
        await devices.server.revokeSecrets(walletID: walletID)
        await direct.refresh()
        #expect(direct.refreshError == .server("unauthorized"))

        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.refreshError == nil)
    }

    @Test func aChangedBalanceBeforeConfirmingAsksAgain() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        let (_, code) = try await devices.otherWallet(books: 1)
        let asked = try #require(try await direct.recover(code: code).confirmation)

        await devices.server.credit(.books3, walletID: try #require(ownWallet).walletID)
        await direct.refresh()
        let again = try #require(try direct.confirmRecovery(asked).confirmation)
        #expect(again.ownBalance == .books(5))
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        #expect(try direct.confirmRecovery(again) == .recovered)
        #expect(direct.account?.booksLeft == 1)
        #expect(await devices.server.count(.recoverWallet) == 1)
    }

    @Test func aConfirmationNeverShowsItsSecret() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let (other, code) = try await devices.otherWallet(books: 1)
        let asked = try #require(try await direct.recover(code: code).confirmation)
        let grantSecret = try #require(await devices.server.lastGrantSecret)
        for text in [String(describing: asked), String(reflecting: asked), "\(asked)", String(describing: Mirror(reflecting: asked).children.map(\.value))] {
            #expect(!text.contains(grantSecret))
            #expect(!text.contains(other))
        }
    }

    // MARK: - One wallet call at a time

    @Test func aSecondLinkWaitsForNothingAndChangesNothing() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 1)
        let direct = try await devices.direct(books: 1)
        let code = try await appStore.createLinkCode()
        await devices.server.pause(.link)
        let first = Task { try await direct.link(code: code.code) }
        await devices.waitForRequest(.link, count: 1)
        #expect(direct.isChangingWallet)
        #expect(!direct.mayChangeWallet)
        // Another page, or the same one opened again, is refused at once.
        await #expect(throws: CreditsBusy.self) { try await direct.link(code: code.code) }
        await #expect(throws: CreditsBusy.self) { try await direct.recover(code: "any") }
        #expect(await devices.server.count(.link) == 1)
        #expect(await devices.server.count(.recoverWallet) == 0)
        await devices.server.resume(.link)
        try await first.value
        #expect(!direct.isChangingWallet)
        #expect(direct.mayChangeWallet)
    }

    @Test func anUnlockWaitsWhileALinkRuns() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 1)
        let direct = try await devices.direct(books: 1)
        let code = try await appStore.createLinkCode()
        await devices.server.pause(.link)
        let link = Task { try await direct.link(code: code.code) }
        await devices.waitForRequest(.link, count: 1)
        await #expect(throws: CreditsBusy.self) { try await direct.unlock(placed: Self.photos) }
        await #expect(throws: CreditsBusy.self) { try await direct.buy(.books1) }
        #expect(await devices.server.count(.unlock) == 0)
        #expect(await devices.server.count(.checkout) == 0)
        // Reading the balance is never blocked.
        await direct.refresh()
        #expect(direct.refreshError == nil)
        await devices.server.resume(.link)
        try await link.value
        _ = try await direct.unlock(placed: Self.photos)
    }

    @Test func aRecoveryWaitsWhileAnUnlockRuns() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 1)
        let (_, code) = try await devices.otherWallet(books: 1)
        await devices.server.pause(.unlock)
        let unlock = Task { try await direct.unlock(placed: Self.photos) }
        await devices.waitForRequest(.unlock, count: 1)
        #expect(direct.isUnlocking)
        #expect(!direct.mayChangeWallet)
        await #expect(throws: CreditsBusy.self) { try await direct.recover(code: code) }
        await #expect(throws: CreditsBusy.self) { try await direct.restore() }
        #expect(await devices.server.count(.recoverWallet) == 0)
        await devices.server.resume(.unlock)
        _ = try await unlock.value
        #expect(!direct.isUnlocking)
        #expect(try await direct.recover(code: code).confirmation == nil)
    }

    @Test func aRestoreWaitsWhileAPurchaseRuns() async throws {
        let devices = TwoDevices()
        let storefront = DirectScripted(server: devices.server, result: .paid(transactionID: nil), kind: .appStore,
                                        waitsOnOffers: true)
        let appStore = try await devices.appStore(books: 0, storefront: storefront)
        await devices.server.pause(.offers)
        let buy = Task { try await appStore.buy(.books1) }
        await devices.waitForRequest(.offers, count: 1)
        #expect(appStore.isBuying)
        let wallets = await devices.server.count(.appleWallet)
        await #expect(throws: CreditsBusy.self) { try await appStore.restore() }
        #expect(await devices.server.count(.appleWallet) == wallets)
        await devices.server.resume(.offers)
        _ = try await buy.value
        try await appStore.restore()
        #expect(await devices.server.count(.appleWallet) == wallets + 1)
    }

    @Test func aPurchaseWaitsWhileARestoreRuns() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 0)
        await devices.server.pause(.appleWallet)
        let restore = Task { try await appStore.restore() }
        await devices.waitForRequest(.appleWallet, count: 2)
        await #expect(throws: CreditsBusy.self) { try await appStore.buy(.books1) }
        #expect(!appStore.isBuying)
        await devices.server.resume(.appleWallet)
        try await restore.value
        _ = try await appStore.buy(.books1)
        #expect(appStore.account?.booksLeft == 1)
    }

    @Test func aConfirmationWaitsWhileAnUnlockRuns() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        let (_, code) = try await devices.otherWallet(books: 1)
        let asked = try #require(try await direct.recover(code: code).confirmation)
        await devices.server.pause(.unlock)
        let unlock = Task { try await direct.unlock(placed: Self.photos) }
        await devices.waitForRequest(.unlock, count: 1)
        #expect(throws: CreditsBusy.self) { try direct.confirmRecovery(asked) }
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        await devices.server.resume(.unlock)
        _ = try await unlock.value
        // The balance changed meanwhile (2 → 1): asked again.
        #expect(try direct.confirmRecovery(asked).confirmation?.ownBalance == .books(1))
    }

    // MARK: - Unfinished unlocks and a switch of wallet

    /// The unlock reached the server (a credit was spent) but its reply was
    /// lost: the request stays saved as unfinished.
    private func unfinishedUnlock(_ account: CreditsAccount, _ devices: TwoDevices) async {
        await devices.server.fail(.unlock, .after(.unreachable))
        await #expect(throws: CreditsError.unreachable) { try await account.unlock(placed: Self.photos) }
        #expect(account.hasPendingUnlock(for: Self.photos))
    }

    @Test func aSwitchToAnotherWalletDropsTheUnfinishedUnlock() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let oldWallet = try #require(direct.account?.walletID)
        await unfinishedUnlock(direct, devices)
        let oldRequest = try #require(await devices.server.unlockRequestIDs.last)
        let (other, code) = try await devices.otherWallet(books: 3)

        let asked = try #require(try await direct.recover(code: code).confirmation)
        // Not agreed yet: the request stays.
        #expect(direct.hasPendingUnlock(for: Self.photos))
        #expect(try direct.confirmRecovery(asked) == .recovered)
        #expect(!direct.hasPendingUnlock(for: Self.photos))

        // Not back after a relaunch either.
        let relaunched = await devices.relaunchDirect()
        #expect(!relaunched.hasPendingUnlock(for: Self.photos))
        #expect(relaunched.account?.walletID == other)

        // A new request, paid by the new wallet: one credit.
        _ = try await relaunched.unlock(placed: Self.photos)
        #expect(await devices.server.unlockRequestIDs.last != oldRequest)
        #expect(await devices.server.booksLeft(walletID: other) == 2)
        #expect(await devices.server.booksLeft(walletID: oldWallet) == 1)
    }

    /// Nothing is lost by dropping the request: back on the old wallet, the
    /// same photos cost nothing, since the server returns its first receipt.
    @Test func backOnTheOldWalletTheSamePhotosCostNothing() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let oldWallet = try #require(direct.account?.walletID)
        await unfinishedUnlock(direct, devices)
        let (_, code) = try await devices.otherWallet(books: 3)
        let away = try #require(try await direct.recover(code: code).confirmation)
        #expect(try direct.confirmRecovery(away) == .recovered)
        #expect(!direct.hasPendingUnlock(for: Self.photos))

        let oldCode = await devices.server.recoveryCode(walletID: oldWallet)
        let back = try #require(try await direct.recover(code: oldCode).confirmation)
        #expect(try direct.confirmRecovery(back) == .recovered)
        #expect(direct.account?.booksLeft == 1)
        let unlocks = await devices.server.count(.unlock)
        _ = try await direct.unlock(placed: Self.photos)
        #expect(await devices.server.count(.unlock) == unlocks + 1)
        #expect(direct.account?.booksLeft == 1)
        #expect(await devices.server.booksLeft(walletID: oldWallet) == 1)
    }

    @Test func keepingThisMacsBooksKeepsTheUnfinishedUnlock() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        await unfinishedUnlock(direct, devices)
        let (_, code) = try await devices.otherWallet(books: 3)
        #expect(try await direct.recover(code: code).confirmation != nil)
        // "Keep this Mac's books" is not confirming.
        #expect(direct.hasPendingUnlock(for: Self.photos))
        #expect(await devices.relaunchDirect().hasPendingUnlock(for: Self.photos))
    }

    @Test func linkingKeepsTheUnfinishedUnlock() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 1)
        let direct = try await devices.direct(books: 2)
        await unfinishedUnlock(direct, devices)
        try await direct.link(code: try await appStore.createLinkCode().code)
        #expect(direct.hasPendingUnlock(for: Self.photos))
        // The request follows the joined wallet's ID on disk too.
        #expect(await devices.relaunchDirect().hasPendingUnlock(for: Self.photos))
        // Finishing it is free: the joined wallet holds the first receipt.
        let before = try #require(direct.account?.booksLeft)
        _ = try await direct.unlock(placed: Self.photos)
        #expect(direct.account?.booksLeft == before)
        #expect(!direct.hasPendingUnlock(for: Self.photos))
    }

    @Test func recoveringTheSameWalletKeepsTheUnfinishedUnlock() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let walletID = try #require(direct.account?.walletID)
        await unfinishedUnlock(direct, devices)
        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.hasPendingUnlock(for: Self.photos))
        _ = try await direct.unlock(placed: Self.photos)
        #expect(direct.account?.booksLeft == 1)
    }

    /// A request that cannot be deleted would come back after a relaunch
    /// and be finished with the new wallet: then the switch does not happen.
    @Test func aRequestThatCannotBeDeletedStopsTheSwitch() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        await unfinishedUnlock(direct, devices)
        let (_, code) = try await devices.otherWallet(books: 3)
        let asked = try #require(try await direct.recover(code: code).confirmation)

        let pending = devices.root.appendingPathComponent("direct-state/pending-unlocks")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: pending.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pending.path) }
        #expect(throws: (any Error).self) { try direct.confirmRecovery(asked) }
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        #expect(direct.hasPendingUnlock(for: Self.photos))
        #expect(await devices.relaunchDirect().hasPendingUnlock(for: Self.photos))
    }

    /// A sideload build that accepts production only gets a recovery code
    /// of a test-mode purchase: nothing changes, neither the unfinished
    /// unlock nor the payment on its way.
    @Test func aRecoveryCodeOfAnotherEnvironmentChangesNothing() async throws {
        let devices = TwoDevices()
        let api = SandboxRecovery(server: devices.server)
        let paying = DirectScripted(server: devices.server, result: .paid(transactionID: nil))
        let direct = try await devices.direct(books: 2, storefront: paying, api: api)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        _ = try await direct.buy(.books3)
        #expect(direct.paymentPending)
        await unfinishedUnlock(direct, devices)
        let (_, code) = try await devices.otherWallet(books: 3)

        do {
            if let asked = try await direct.recover(code: code).confirmation {
                _ = try direct.confirmRecovery(asked)
            }
            Issue.record("a sandbox wallet was adopted")
        } catch {
            #expect(error as? CreditsError == .server("environment_mismatch"))
        }

        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        #expect(direct.hasPendingUnlock(for: Self.photos))
        #expect(direct.paymentPending)
        #expect(await devices.relaunchDirect().hasPendingUnlock(for: Self.photos))
    }

    /// The Keychain refuses the new wallet: the unfinished unlock and the
    /// payment on its way are kept as they were.
    @Test func aWalletThatCannotBeSavedKeepsTheUnfinishedUnlockAndThePayment() async throws {
        let devices = TwoDevices()
        let store = RefusingWalletStore(base: devices.directWallets)
        let paying = DirectScripted(server: devices.server, result: .paid(transactionID: nil))
        let direct = try await devices.direct(books: 2, storefront: paying, wallets: store)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        _ = try await direct.buy(.books3)
        await unfinishedUnlock(direct, devices)
        let (_, code) = try await devices.otherWallet(books: 3)
        let asked = try #require(try await direct.recover(code: code).confirmation)

        store.refuses.withLock { $0 = true }
        #expect(throws: KeychainError(status: -34018)) { try direct.confirmRecovery(asked) }

        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)
        #expect(direct.hasPendingUnlock(for: Self.photos))
        #expect(direct.paymentPending)
        #expect(await devices.relaunchDirect().hasPendingUnlock(for: Self.photos))
    }

    // MARK: - Which code brings back which books

    /// A Mac joined to an App Store wallet switches to another wallet by
    /// recovery code. A new link code from the App Store device then
    /// brings the App Store books back: both balances on this Mac.
    @Test func aNewLinkCodeBringsBackAppStoreBooksAfterARecovery() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 3)
        let direct = try await devices.direct(books: 0)
        try await direct.link(code: try await appStore.createLinkCode().code)
        #expect(direct.account?.booksLeft == 3)

        let (_, code) = try await devices.otherWallet(books: 2)
        let asked = try #require(try await direct.recover(code: code).confirmation)
        #expect(asked.ownBalance == .books(3))
        #expect(try direct.confirmRecovery(asked) == .recovered)
        #expect(direct.account?.booksLeft == 2)

        try await direct.link(code: try await appStore.createLinkCode().code)
        #expect(direct.account?.booksLeft == 5)
        await appStore.refresh()
        #expect(appStore.account?.booksLeft == 5)
    }

    // MARK: - Restore

    /// A payment counted while the restore sends unfinished transactions
    /// shows at once.
    @Test func aPaymentCountedDuringARestoreShowsAtOnce() async throws {
        let devices = TwoDevices()
        let front = CountingDuringRestore(server: devices.server)
        let appStore = try await devices.appStore(books: 0, storefront: front)
        #expect(appStore.account?.booksLeft == 0)
        try await appStore.restore()
        #expect(appStore.account?.booksLeft == 3)
    }

    static let photos = (0..<4).map { PhotoFingerprint(id: "photo-\($0)", capturedAt: nil, width: 100, height: 100) }

    @Test func theSameWalletNeverAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let walletID = try #require(direct.account?.walletID)
        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 2)
    }

    @Test func anEmptyBalanceIsReplacedWithoutAsking() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0)
        let other = try await devices.server.createWallet()
        await devices.server.credit(.books1, walletID: other.walletID)
        let code = await devices.server.recoveryCode(walletID: other.walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 1)
    }

    @Test func resendingAlwaysSucceedsForAnyAddress() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: nil)
        try await direct.resendRecoveryCode(email: "someone@example.com")
        try await direct.resendRecoveryCode(email: "nobody@example.com")
        #expect(await devices.server.count(.resendRecoveryCode) == 2)
    }
}

private extension CreditsAccount.RecoveryOutcome {
    var confirmation: CreditsAccount.RecoveryConfirmation? {
        if case .needsConfirmation(let asked) = self { return asked }
        return nil
    }
}

/// The fake server, except that every recovery code brings a sandbox
/// wallet: a code from a test-mode purchase.
private struct SandboxRecovery: CreditsAPI {
    let server: FakeCreditsServer

    func recoverWallet(code: String) async throws -> WalletGrant {
        var grant = try await server.recoverWallet(code: code)
        grant.environment = .sandbox
        grant.account.environment = .sandbox
        return grant
    }

    func createWallet() async throws -> WalletGrant { try await server.createWallet() }
    func appleWallet(appTransaction: String) async throws -> WalletGrant {
        try await server.appleWallet(appTransaction: appTransaction)
    }
    func resendRecoveryCode(email: String) async throws { try await server.resendRecoveryCode(email: email) }
    func account(secret: String) async throws -> Account { try await server.account(secret: secret) }
    func submitAppleTransaction(_ transaction: String, secret: String) async throws -> Account {
        try await server.submitAppleTransaction(transaction, secret: secret)
    }
    func offers() async throws -> [ServerOffer] { try await server.offers() }
    func checkout(pack: BookPack, currency: String, secret: String) async throws -> URL {
        try await server.checkout(pack: pack, currency: currency, secret: secret)
    }
    func unlock(requestID: String, digest: String, secret: String) async throws -> UnlockReply {
        try await server.unlock(requestID: requestID, digest: digest, secret: secret)
    }
    func createLinkCode(secret: String) async throws -> LinkCode { try await server.createLinkCode(secret: secret) }
    func link(code: String, secret: String) async throws -> Account { try await server.link(code: code, secret: secret) }
}

/// A wallet store that refuses to save once told to, like a locked Keychain.
private final class RefusingWalletStore: WalletStoring {
    let base: InMemoryWalletStore
    let refuses = Mutex(false)

    init(base: InMemoryWalletStore) {
        self.base = base
    }

    func wallet(in environment: CreditsEnvironment) throws -> Wallet? { try base.wallet(in: environment) }

    func save(_ wallet: Wallet) throws {
        if refuses.withLock({ $0 }) { throw KeychainError(status: -34018) }
        try base.save(wallet)
    }
}

/// Answers every purchase with one fixed result; wallets come from the fake.
private struct DirectScripted: Storefront {
    let server: FakeCreditsServer
    let result: BuyResult
    var kind: StoreKind = .direct
    /// `buy` waits on the fake's `offers` call, so a test can pause it.
    var waitsOnOffers = false
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant {
        kind == .appStore ? try await server.appleWallet(appTransaction: "scripted") : try await server.createWallet()
    }
    func restoreWallet() async throws -> WalletGrant { try await obtainWallet() }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        if waitsOnOffers { _ = try await server.offers() }
        return result
    }
}

/// App Store kind. `submitUnfinished` stands for a transaction the server
/// counts while the restore runs: the server's balance grows, but no reply
/// reaches the account through this call.
private struct CountingDuringRestore: Storefront {
    let server: FakeCreditsServer
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await server.appleWallet(appTransaction: "restore") }
    func restoreWallet() async throws -> WalletGrant { try await obtainWallet() }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult { .cancelled }
    @MainActor func submitUnfinished(to account: CreditsAccount, retryingRefused: Bool) async {
        guard retryingRefused, let id = account.account?.walletID else { return }
        await server.credit(.books3, walletID: id)
    }
}
