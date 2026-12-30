import Foundation
import StoreKit
import Synchronization
import Testing
@testable import Credits

/// StoreKit stand-in. Transactions are signed as `<pack>:<id>`, which
/// `FakeCreditsServer` understands, so the storefront's default encoding
/// (send the signed form as it is) reaches the fake unchanged.
private final class FakeTransactions: AppStoreTransactions {
    enum Next: Sendable { case paid, pending, cancelled }

    private struct State {
        var next: [Next] = []
        var nextID: UInt64 = 1
        var unfinished: [UInt64: StoreTransaction] = [:]
        var finished: [UInt64] = []
        var entitlements: [StoreTransaction] = []
        var history: [StoreTransaction] = []
        var purchases: [String] = []
        var tokens: [UUID] = []
        var appTransactionCalls: [Bool] = []
        var updatesCalls = 0
        var continuation: AsyncStream<StoreTransaction>.Continuation?
    }

    private let state = Mutex(State())
    /// While on, `appTransaction` waits until released.
    private let appTransactionHold = Mutex<(on: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))
    let environment: StoreEnvironment?
    /// Runs when a purchase was paid, before `purchase` returns.
    let onPurchased = Mutex<(@Sendable (StoreTransaction) async -> Void)?>(nil)

    init(environment: StoreEnvironment? = .production) {
        self.environment = environment
    }

    func willPurchase(_ next: Next) { state.withLock { $0.next.append(next) } }
    var purchases: [String] { state.withLock { $0.purchases } }
    var tokens: [UUID] { state.withLock { $0.tokens } }
    var finished: [UInt64] { state.withLock { $0.finished } }
    var unfinishedIDs: Set<UInt64> { state.withLock { Set($0.unfinished.keys) } }
    var updatesCalls: Int { state.withLock { $0.updatesCalls } }
    var appTransactionCalls: [Bool] { state.withLock { $0.appTransactionCalls } }

    /// A new unfinished transaction, as the store would hold it.
    @discardableResult
    func makeTransaction(_ productID: String, revoked: Bool = false, unfinished: Bool = true) -> StoreTransaction {
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            let signed = "\(BookPack(appStoreProductID: productID)?.rawValue ?? "tip"):\(id)"
            let transaction = StoreTransaction(id: id, productID: productID, signed: signed, isRevoked: revoked) { [weak self] in
                self?.state.withLock { state in
                    state.finished.append(id)
                    state.unfinished[id] = nil
                }
            }
            if unfinished { state.unfinished[id] = transaction }
            return transaction
        }
    }

    func transaction(_ id: UInt64) -> StoreTransaction? { state.withLock { $0.unfinished[id] } }

    /// The refund of an earlier transaction: the same ID, now revoked.
    func makeRefund(of id: UInt64, productID: String) -> StoreTransaction {
        let signed = "\(BookPack(appStoreProductID: productID)?.rawValue ?? "tip"):\(id)"
        return StoreTransaction(id: id, productID: productID, signed: signed, isRevoked: true) { [weak self] in
            self?.state.withLock { state in
                state.finished.append(id)
                state.unfinished[id] = nil
            }
        }
    }

    func addHistory(_ transaction: StoreTransaction) { state.withLock { $0.history.append(transaction) } }

    func addEntitlement(_ transaction: StoreTransaction) { state.withLock { $0.entitlements.append(transaction) } }

    /// Delivers a transaction through `Transaction.updates`.
    func pushUpdate(_ transaction: StoreTransaction) {
        state.withLock { state in
            state.unfinished[transaction.id] = transaction
            state.continuation?.yield(transaction)
        }
    }

    func products(_ ids: [String]) async throws -> [StoreProduct] {
        ids.map { StoreProduct(id: $0, price: 4.99, currencyCode: "EUR", displayPrice: "€4.99") }
    }

    func purchase(_ productID: String, appAccountToken: UUID) async throws -> StorePurchase {
        let next = state.withLock { state -> Next in
            state.purchases.append(productID)
            state.tokens.append(appAccountToken)
            return state.next.isEmpty ? .paid : state.next.removeFirst()
        }
        switch next {
        case .paid:
            let transaction = makeTransaction(productID)
            if let hook = onPurchased.withLock({ $0 }) { await hook(transaction) }
            return .purchased(transaction)
        case .pending: return .pending
        case .cancelled: return .cancelled
        }
    }

    func appTransaction(refresh: Bool) async throws -> AppTransactionInfo {
        state.withLock { $0.appTransactionCalls.append(refresh) }
        await withCheckedContinuation { continuation in
            let waits = appTransactionHold.withLock { hold in
                if hold.on { hold.waiting.append(continuation) }
                return hold.on
            }
            if !waits { continuation.resume() }
        }
        return AppTransactionInfo(signed: "fake-app-transaction", environment: environment)
    }

    /// `AppTransaction` answers only after `releaseAppTransaction()`, like a slow first launch.
    func holdAppTransaction() { appTransactionHold.withLock { $0.on = true } }

    func releaseAppTransaction() {
        let waiting = appTransactionHold.withLock { hold in
            defer { hold = (false, []) }
            return hold.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func unfinished() async -> [StoreTransaction] {
        state.withLock { $0.unfinished.values.sorted { $0.id < $1.id } }
    }

    func currentEntitlements() async -> [StoreTransaction] {
        state.withLock { $0.entitlements }
    }

    func history() async -> [StoreTransaction] {
        state.withLock { $0.history }
    }

    func updates() -> AsyncStream<StoreTransaction> {
        let (stream, continuation) = AsyncStream.makeStream(of: StoreTransaction.self)
        state.withLock { state in
            state.updatesCalls += 1
            state.continuation = continuation
        }
        return stream
    }
}

private final class Clock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_797_500_000))
    var now: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

private final class Sleeps: Sendable {
    private let list = Mutex<[Duration]>([])
    var all: [Duration] { list.withLock { $0 } }
    func record(_ duration: Duration) { list.withLock { $0.append(duration) } }
}

@MainActor
private final class Harness {
    let server = FakeCreditsServer()
    let store: FakeTransactions
    let wallets = InMemoryWalletStore()
    let clock = Clock()
    let sleeps = Sleeps()
    let opened = Mutex<[URL]>([])
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("StorefrontTests-\(UUID().uuidString)")

    init(environment: StoreEnvironment? = .production) {
        store = FakeTransactions(environment: environment)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func appStoreFront() -> AppStoreStorefront {
        AppStoreStorefront(api: server, transactions: store)
    }

    func account(storefront: any Credits.Storefront, accepted: Set<CreditsEnvironment> = [.production]) -> CreditsAccount {
        CreditsAccount(api: server, storefront: storefront, wallets: wallets,
                       archive: UnlockArchive(directory: root.appendingPathComponent("archive")),
                       verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: accepted),
                       directory: root.appendingPathComponent("state"))
    }

    /// An App Store account, its storefront, and a lifecycle around them.
    func appStore(debug: Bool = false) -> (CreditsAccount, AppStoreStorefront, CreditsLifecycle) {
        let front = appStoreFront()
        let account = account(storefront: front)
        let clock = clock, sleeps = sleeps
        let lifecycle = CreditsLifecycle(account: account, kind: .appStore, appStore: front, debug: debug,
                                         now: { clock.now }, sleep: { sleeps.record($0) })
        return (account, front, lifecycle)
    }

    func directFront() -> DirectStorefront {
        DirectStorefront(api: server, locale: Locale(identifier: "de_DE")) { [weak self] url in
            self?.opened.withLock { $0.append(url) }
        }
    }

    func direct() -> (CreditsAccount, CreditsLifecycle) {
        let account = account(storefront: directFront())
        let clock = clock, sleeps = sleeps
        let lifecycle = CreditsLifecycle(account: account, kind: .direct, appStore: nil, debug: false,
                                         now: { clock.now }, sleep: { sleeps.record($0) })
        return (account, lifecycle)
    }

    func walletID() throws -> String {
        try #require(try wallets.wallet(in: .production)).walletID
    }
}

/// Waits for a background listener to catch up.
@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<200 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
@Suite struct StorefrontTests {
    // MARK: - App Store

    @Test func aPurchaseIsSubmittedThenFinishedWithTheWalletAsToken() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()

        let url = try await account.buy(.books3)

        #expect(url == nil)
        #expect(account.account?.booksLeft == 3)
        #expect(h.store.finished == [1])
        #expect(h.store.tokens == [UUID(uuidString: try h.walletID())])
        #expect(h.store.purchases == ["com.graphicMeat.PhotoBooks.books.3"])
    }

    @Test func serverFailureLeavesTheTransactionUnfinishedAndShowsThePayment() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))

        let url = try await account.buy(.books1)

        #expect(url == nil)
        #expect(account.paymentPending)
        #expect(h.store.finished.isEmpty)
        #expect(h.store.unfinishedIDs == [1])
    }

    @Test func theNextStartSubmitsAndFinishesIt() async throws {
        let h = Harness()
        let (first, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await first.buy(.books1)

        // Relaunch: a new account, storefront and lifecycle on the same store.
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value

        #expect(account.account?.booksLeft == 1)
        #expect(h.store.finished == [1])
        #expect(await h.server.booksLeft(walletID: try h.walletID()) == 1)
    }

    @Test func aPaidPurchaseCompletesAtTheNextRefreshWithoutARestart() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books3)
        #expect(account.paymentPending)

        await account.refresh()

        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
        #expect(h.store.finished == [1])
    }

    @Test func unauthorizedAfterPaymentNeverChargesTwice() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await account.refresh()
        await h.server.revokeSecrets(walletID: try h.walletID())

        let url = try await account.buy(.books3)

        #expect(url == nil)
        #expect(h.store.purchases.count == 1)
        #expect(account.paymentPending)
        #expect(h.store.finished.isEmpty)

        // The refresh renews the wallet and sends the same transaction again.
        await account.refresh()
        #expect(h.store.purchases.count == 1)
        #expect(account.account?.booksLeft == 3)
        #expect(h.store.finished == [1])
        #expect(!account.paymentPending)
    }

    @Test(arguments: ["not_verified", "environment_mismatch", "bad_request"])
    func aDefiniteRefusalShowsAProblemAndWaitsForARestore(_ code: String) async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.server(code)))

        let url = try await account.buy(.books1)

        #expect(url == nil)
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == .server(code))
        #expect(h.store.unfinishedIDs == [1])

        // Not sent again on its own before the next launch.
        await account.refresh()
        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(h.store.finished.isEmpty)
        #expect(account.paymentProblem == .server(code))

        // A restore the user started sends it at once.
        try await account.restore()
        #expect(await h.server.count(.submitAppleTransaction) == 2)
        #expect(h.store.finished == [1])
        #expect(account.paymentProblem == nil)
        #expect(account.account?.booksLeft == 1)
    }

    @Test func aRefusalAtLaunchIsSentAgainAtTheNextLaunch() async throws {
        let h = Harness()
        h.store.makeTransaction(BookPack.books3.appStoreProductID)
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))

        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        await account.refresh()

        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == .server("not_verified"))
        #expect(h.store.finished.isEmpty)

        let (relaunched, _, next) = h.appStore()
        await next.launch()
        await next.listenerStart?.value
        await relaunched.refresh()
        #expect(h.store.finished == [1])
        #expect(relaunched.account?.booksLeft == 3)
    }

    @Test(arguments: [CreditsError.unreachable, .server("rate_limited"), .server("not_configured")])
    func aTemporaryFailureAfterPaymentShowsThePaymentAsOnItsWay(_ error: CreditsError) async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(error))

        _ = try await account.buy(.books1)

        #expect(account.paymentPending)
        #expect(account.paymentProblem == nil)
        #expect(h.store.unfinishedIDs == [1])
    }

    // MARK: - Payments tracked by transaction

    /// Counted by the server and cached, killed before finish(), relaunched offline.
    @Test func aPaymentCountedBeforeAKillClearsAfterAnOfflineLaunch() async throws {
        let h = Harness()
        let (first, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .after(.unreachable))
        _ = try await first.buy(.books1)
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        await first.refresh()
        #expect(first.account?.booksLeft == 1)
        #expect(h.store.unfinishedIDs == [1])

        await h.server.setOffline(true)
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        #expect(account.account?.booksLeft == 1)
        #expect(account.paymentPending)

        await h.server.setOffline(false)
        await account.refresh()
        #expect(h.store.finished == [1])
        #expect(account.account?.booksLeft == 1)
        #expect(!account.paymentPending)
    }

    @Test func aRefusalAfterAnAwaitedPaymentKeepsItWaiting() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books1)
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        _ = try await account.buy(.books3)

        #expect(account.paymentPending)
        #expect(account.paymentProblem == .server("not_verified"))

        // The awaited one is counted; the refused one waits for a restore.
        await account.refresh()
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == .server("not_verified"))
        #expect(account.account?.booksLeft == 1)
    }

    @Test func anAwaitedPaymentAfterARefusalShowsBoth() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        _ = try await account.buy(.books3)
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books1)

        #expect(account.paymentPending)
        #expect(account.paymentProblem == .server("not_verified"))
    }

    @Test func twoAwaitedPaymentsStayPendingUntilBothAreCounted() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books1)
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books3)

        // Only the second is counted.
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        #expect(account.paymentPending)

        await account.refresh()
        #expect(account.account?.booksLeft == 4)
        #expect(!account.paymentPending)
    }

    @Test func aRefusedRefundShowsNoProblemAndKeepsNoneVisible() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        h.store.pushUpdate(h.store.makeTransaction(BookPack.books3.appStoreProductID, revoked: true, unfinished: false))
        await eventually { await h.server.count(.submitAppleTransaction) == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(account.paymentProblem == nil)

        await h.server.fail(.submitAppleTransaction, .before(.server("environment_mismatch")))
        _ = try await account.buy(.books1)
        #expect(account.paymentProblem == .server("environment_mismatch"))

        // The restore sends both: the refund is refused again, the purchase counted.
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        try await account.restore()
        #expect(h.store.finished == [2])
        #expect(account.paymentProblem == nil)
    }

    @Test func aBalanceChangedForAnotherReasonLeavesTheAwaitedPayment() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        _ = try await account.buy(.books1)
        #expect(account.paymentPending)

        // Credits from elsewhere arrive while the payment still cannot be sent.
        await h.server.credit(.books3, walletID: try h.walletID())
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        #expect(account.paymentPending)

        // A credit is spent.
        _ = try await account.unlock(placed: [PhotoFingerprint(id: "a", capturedAt: nil, width: 1, height: 1)])
        #expect(account.account?.booksLeft == 2)
        #expect(account.paymentPending)

        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
    }

    // MARK: - Purchase and listener report one transaction

    @Test func aListenerFailureThenACreditedPurchaseLeavesNothingPending() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        let store = h.store
        // The update arrives first and its send fails before purchase() returns.
        h.store.onPurchased.withLock {
            $0 = { transaction in
                store.pushUpdate(transaction)
                for _ in 0..<200 {
                    let failed = await MainActor.run { account.paymentPending }
                    if failed { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        _ = try await account.buy(.books1)

        #expect(h.store.finished == [1])
        #expect(account.account?.booksLeft == 1)
        #expect(!account.paymentPending)
        await account.refresh()
        #expect(!account.paymentPending)
    }

    @Test func aListenerRefusalThenACreditedPurchaseShowsNoProblem() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        let store = h.store
        h.store.onPurchased.withLock {
            $0 = { transaction in
                store.pushUpdate(transaction)
                for _ in 0..<200 {
                    let refused = await MainActor.run { account.paymentProblem != nil }
                    if refused { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        _ = try await account.buy(.books1)

        #expect(h.store.finished == [1])
        #expect(account.paymentProblem == nil)
        #expect(!account.paymentPending)
        let sent = await h.server.count(.submitAppleTransaction)
        try await account.restore()
        #expect(await h.server.count(.submitAppleTransaction) == sent)
        #expect(account.paymentProblem == nil)
    }

    @Test func aRefusalRecordedBeforeBuyReturnsIsKept() async throws {
        let h = Harness()
        let box = AccountBox()
        let account = h.account(storefront: RefusedWhileBuying(server: h.server, box: box))
        box.account = account

        _ = try await account.buy(.books1)

        #expect(account.paymentProblem == .server("not_verified"))
        #expect(!account.paymentPending)
    }

    // MARK: - A counted purchase whose reply came after a newer one

    /// The server counted the purchase, its reply came after a newer one
    /// that did not include it, and reading again failed: the payment shows
    /// as on its way until a reply that includes it is applied.
    @Test func aCountedPurchaseShowsAsOnItsWayUntilTheBalanceIsRead() async throws {
        let h = Harness()
        let box = AccountBox()
        let account = h.account(storefront: CountedOutOfOrder(server: h.server, box: box))
        box.account = account
        await account.refresh()

        _ = try await account.buy(.books3)

        #expect(account.account?.booksLeft == 0)
        #expect(account.paymentPending)
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
    }

    /// A credit spent elsewhere meanwhile makes the balance look unchanged:
    /// the next applied reply still clears it.
    @Test func aCountedPurchaseClearsEvenWhenTheBalanceLooksUnchanged() async throws {
        let h = Harness()
        let box = AccountBox()
        let account = h.account(storefront: CountedOutOfOrder(server: h.server, box: box, spendElsewhere: true))
        box.account = account
        await account.refresh()
        await h.server.credit(.books1, walletID: try h.walletID())
        await account.refresh()

        _ = try await account.buy(.books1)

        #expect(account.account?.booksLeft == 1)
        #expect(account.paymentPending)
        await account.refresh()
        #expect(account.account?.booksLeft == 1)
        #expect(!account.paymentPending)
    }

    /// The same through the transaction listener.
    @Test func aCountedUpdateShowsAsOnItsWayUntilTheBalanceIsRead() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        await h.server.pause(.submitAppleTransaction)
        h.store.pushUpdate(h.store.makeTransaction(BookPack.books3.appStoreProductID, unfinished: false))
        await eventually { await h.server.count(.submitAppleTransaction) == 1 }
        // A newer read, answered before the purchase is counted.
        await account.refresh()
        #expect(account.account?.booksLeft == 0)
        await h.server.fail(.account, .before(.unreachable))
        await h.server.resume(.submitAppleTransaction)
        await eventually { h.store.finished == [1] }

        #expect(h.store.finished == [1])
        #expect(account.account?.booksLeft == 0)
        #expect(account.paymentPending)
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
    }

    // MARK: - A refused transaction awaited again

    /// The listener's send was refused, then buy()'s own send failed for a
    /// temporary reason: the next refresh sends it again.
    @Test func aRefusalThenATemporaryFailureInBuyIsSentAtTheNextRefresh() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        let store = h.store
        h.store.onPurchased.withLock {
            $0 = { transaction in
                store.pushUpdate(transaction)
                for _ in 0..<200 {
                    let refused = await MainActor.run { account.paymentProblem != nil }
                    if refused { break }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        _ = try await account.buy(.books1)
        #expect(account.paymentPending)
        #expect(account.paymentProblem == nil)

        await account.refresh()
        #expect(h.store.finished == [1])
        #expect(account.account?.booksLeft == 1)
        #expect(!account.paymentPending)
    }

    /// Refused at launch, then a restore's send failed for a temporary
    /// reason: the next refresh sends it again.
    @Test func aRefusalThenATemporaryFailureInRestoreIsSentAtTheNextRefresh() async throws {
        let h = Harness()
        h.store.makeTransaction(BookPack.books3.appStoreProductID)
        await h.server.fail(.submitAppleTransaction, .before(.server("not_verified")))
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        #expect(account.paymentProblem == .server("not_verified"))

        await h.server.fail(.submitAppleTransaction, .before(.unreachable))
        try await account.restore()
        #expect(account.paymentPending)
        #expect(h.store.finished.isEmpty)

        await account.refresh()
        #expect(h.store.finished == [1])
        #expect(account.account?.booksLeft == 3)
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == nil)
    }

    /// A refund of a purchase counted earlier in this session is sent and finished.
    @Test func aRefundOfAPurchaseCountedThisSessionIsSentAndFinished() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        _ = try await account.buy(.books3)
        #expect(h.store.finished == [1])

        h.store.pushUpdate(h.store.makeRefund(of: 1, productID: BookPack.books3.appStoreProductID))
        await eventually { h.store.finished == [1, 1] }

        #expect(h.store.finished == [1, 1])
        #expect(await h.server.count(.submitAppleTransaction) == 2)
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == nil)
    }

    @Test func anUnsentPaymentAtAnOfflineLaunchShowsAsPending() async throws {
        let h = Harness()
        h.store.makeTransaction(BookPack.books1.appStoreProductID)
        h.store.makeTransaction(BookPack.books3.appStoreProductID, revoked: true)
        await h.server.setOffline(true)

        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value

        #expect(account.paymentPending)
        #expect(h.store.finished.isEmpty)

        await h.server.setOffline(false)
        await account.refresh()
        #expect(!account.paymentPending)
        #expect(Set(h.store.finished) == [1, 2])
    }

    @Test func anOfflineRefundAloneShowsNoPayment() async throws {
        let h = Harness()
        h.store.makeTransaction(BookPack.books3.appStoreProductID, revoked: true)
        await h.server.setOffline(true)

        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value

        #expect(!account.paymentPending)
    }

    @Test func anUnknownProductIsNeitherFinishedNorSent() async throws {
        let h = Harness()
        h.store.makeTransaction("com.graphicMeat.PhotoBooks.books.5")
        h.store.makeTransaction("com.graphicMeat.PhotoBooks.tip.tofu")

        let (_, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        h.store.pushUpdate(h.store.makeTransaction("com.graphicMeat.PhotoBooks.something", unfinished: false))
        try await Task.sleep(for: .milliseconds(100))

        #expect(h.store.finished.isEmpty)
        #expect(await h.server.count(.submitAppleTransaction) == 0)
    }

    @Test func onlyAVerifiedAppTransactionSetsTheEnvironment() {
        #expect(AppStoreStorefront.storeEnvironment(.sandbox, verified: false) == nil)
        #expect(AppStoreStorefront.storeEnvironment(.production, verified: false) == nil)
        #expect(AppStoreStorefront.storeEnvironment(.sandbox, verified: true) == .sandbox)
        #expect(AppStoreStorefront.storeEnvironment(.production, verified: true) == .production)
        #expect(AppStoreStorefront.storeEnvironment(.xcode, verified: true) == .xcode)
    }

    /// purchase() and Transaction.updates deliver one transaction at once.
    @Test func purchaseFirstThenTheSameUpdateIsSentAndFinishedOnce() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.pause(.submitAppleTransaction)

        async let bought = account.buy(.books1)
        // The purchase's own send is on its way (held by the server)...
        await eventually { await h.server.count(.submitAppleTransaction) == 1 }
        // ...when the same transaction comes through the updates.
        h.store.pushUpdate(try #require(h.store.transaction(1)))
        try await Task.sleep(for: .milliseconds(50))
        await h.server.resume(.submitAppleTransaction)
        _ = try await bought
        try await Task.sleep(for: .milliseconds(50))

        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(h.store.finished == [1])
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 1)
    }

    @Test func updateFirstThenTheSamePurchaseIsSentAndFinishedOnce() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await h.server.pause(.submitAppleTransaction)
        let server = h.server, store = h.store
        // The update arrives and is being sent before purchase() returns.
        h.store.onPurchased.withLock {
            $0 = { transaction in
                store.pushUpdate(transaction)
                for _ in 0..<200 where await server.count(.submitAppleTransaction) == 0 {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        }

        _ = try await account.buy(.books1)
        #expect(account.paymentPending)

        await h.server.resume(.submitAppleTransaction)
        await eventually { h.store.finished == [1] && !account.paymentPending }

        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(h.store.finished == [1])
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 1)
    }

    @Test func askToBuyReturnsPendingAndTheLaterUpdateAddsTheCredit() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        h.store.willPurchase(.pending)

        let url = try await account.buy(.books1)
        #expect(url == nil)
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 0)

        h.store.pushUpdate(h.store.makeTransaction(BookPack.books1.appStoreProductID, unfinished: false))
        await eventually { account.account?.booksLeft == 1 }

        #expect(account.account?.booksLeft == 1)
        await eventually { h.store.finished == [1] }
        #expect(h.store.finished == [1])
    }

    @Test func cancellingChangesNothing() async throws {
        let h = Harness()
        let (account, _, _) = h.appStore()
        await account.refresh()
        let before = await h.server.requests
        h.store.willPurchase(.cancelled)

        let url = try await account.buy(.books10)

        #expect(url == nil)
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 0)
        #expect(await h.server.requests == before)
        #expect(h.store.finished.isEmpty)
    }

    @Test func theSixOldTipsAreKnown() {
        #expect(AppStoreStorefront.retiredTipProductIDs == Set(
            ["coffee", "burger", "steak", "bbq", "brisket", "feast"].map { "com.graphicMeat.PhotoBooks.tip.\($0)" }))
    }

    /// Tips were finished when they were bought: only the history has them.
    @Test(arguments: AppStoreStorefront.retiredTipProductIDs.sorted())
    func anOldTipGivesLifetimeAtLaunch(tip: String) async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        h.store.addHistory(h.store.makeTransaction(tip, unfinished: false))

        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        await account.refresh()

        #expect(account.account?.unlimited == .lifetime)
        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(!account.paymentPending)
        #expect(account.paymentProblem == nil)
    }

    /// Books bought before are in the wallet already.
    @Test func otherPurchasesInTheHistoryAreNotSentAgain() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        h.store.addHistory(h.store.makeTransaction(BookPack.books3.appStoreProductID, unfinished: false))

        await lifecycle.launch()
        await lifecycle.listenerStart?.value

        #expect(await h.server.count(.submitAppleTransaction) == 0)
        #expect(account.account?.unlimited == nil)
    }

    @Test func aRestoreSendsOldTips() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        h.store.addHistory(h.store.makeTransaction("com.graphicMeat.PhotoBooks.tip.steak", unfinished: false))

        try await account.restore()

        #expect(account.account?.unlimited == .lifetime)
    }

    /// An Ask to Buy approved late.
    @Test func aTipThatArrivesLateGivesLifetimeAndIsFinished() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await lifecycle.listenerStart?.value

        h.store.pushUpdate(h.store.makeTransaction("com.graphicMeat.PhotoBooks.tip.coffee"))
        await eventually { h.store.finished == [1] }
        await account.refresh()

        #expect(account.account?.unlimited == .lifetime)
    }

    @Test func aRefundIsSubmittedThenFinished() async throws {
        let h = Harness()
        let (_, _, lifecycle) = h.appStore()
        await lifecycle.launch()

        h.store.pushUpdate(h.store.makeTransaction(BookPack.books3.appStoreProductID, revoked: true, unfinished: false))
        await eventually { h.store.finished == [1] }

        #expect(await h.server.count(.submitAppleTransaction) == 1)
        #expect(h.store.finished == [1])
    }

    @Test func aLifetimePackInCurrentEntitlementsIsSubmittedAtLaunch() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        h.store.addEntitlement(h.store.makeTransaction(BookPack.lifetime.appStoreProductID, unfinished: false))

        await lifecycle.launch()
        await lifecycle.listenerStart?.value
        await account.refresh()

        #expect(account.account?.unlimited == .lifetime)
        #expect(await h.server.count(.submitAppleTransaction) == 1)
    }

    @Test func twoWindowsShareOneListener() async throws {
        let h = Harness()
        let (_, front, lifecycle) = h.appStore()

        async let first: Void = lifecycle.launch()
        async let second: Void = lifecycle.launch()
        _ = await (first, second)
        await lifecycle.becameActive()
        let account = h.account(storefront: front)
        #expect(front.start(account: account) == nil)

        #expect(h.store.updatesCalls == 1)
    }

    /// A slow `AppTransaction` at launch: updates are caught from the start
    /// and handled once it answers, not at the next launch.
    @Test func theListenerIsSubscribedBeforeTheAppTransactionAnswers() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        h.store.holdAppTransaction()

        let launching = Task { await lifecycle.launch() }
        await eventually { !h.store.appTransactionCalls.isEmpty }
        #expect(!h.store.appTransactionCalls.isEmpty)
        #expect(h.store.updatesCalls == 1)
        let approved = h.store.makeTransaction(BookPack.books3.appStoreProductID, unfinished: false)
        h.store.pushUpdate(approved)

        h.store.releaseAppTransaction()
        await launching.value
        await eventually { h.store.finished.contains(approved.id) }

        #expect(h.store.finished.contains(approved.id))
        #expect(h.store.updatesCalls == 1)
        await account.refresh()
        #expect(account.account?.booksLeft == 3)
    }

    @Test func automaticCallsNeverAskForThePasswordButARestoreDoes() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        await account.refresh()
        #expect(!h.store.appTransactionCalls.isEmpty)
        #expect(!h.store.appTransactionCalls.contains(true))

        try await account.restore()

        #expect(h.store.appTransactionCalls.last == true)
        #expect(h.store.appTransactionCalls.filter { $0 }.count == 1)
    }

    @Test func offersComeFromTheStoreInPackOrder() async throws {
        let h = Harness()
        let offers = try await h.appStoreFront().offers()
        #expect(offers.map(\.pack) == BookPack.allCases)
    }

    // MARK: - Environments

    struct EnvironmentCase: Sendable, CustomTestStringConvertible {
        let kind: StoreKind
        let debug: Bool
        let store: StoreEnvironment?
        let accepted: Set<CreditsEnvironment>
        var testDescription: String { "\(kind) debug=\(debug) \(String(describing: store))" }
    }

    @Test(arguments: [
        EnvironmentCase(kind: .appStore, debug: false, store: .production, accepted: [.production]),
        EnvironmentCase(kind: .appStore, debug: false, store: nil, accepted: [.production]),
        EnvironmentCase(kind: .appStore, debug: false, store: .xcode, accepted: [.production]),
        EnvironmentCase(kind: .appStore, debug: false, store: .sandbox, accepted: [.sandbox]),
        EnvironmentCase(kind: .direct, debug: false, store: nil, accepted: [.production]),
        EnvironmentCase(kind: .direct, debug: false, store: .sandbox, accepted: [.production]),
        EnvironmentCase(kind: .appStore, debug: true, store: .production, accepted: [.production, .sandbox]),
        EnvironmentCase(kind: .direct, debug: true, store: nil, accepted: [.production, .sandbox])
    ])
    func acceptedEnvironments(_ c: EnvironmentCase) {
        #expect(CreditsLifecycle.acceptedEnvironments(kind: c.kind, debug: c.debug, appStore: c.store) == c.accepted)
    }

    @Test func aProductionBuildRefusesSandboxData() async throws {
        let h = Harness(environment: .production)
        let sandbox = FakeCreditsServer(environment: .sandbox)
        let grant = try await sandbox.createWallet()
        try h.wallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: .sandbox))
        let placed = [PhotoFingerprint(id: "a", capturedAt: nil, width: 1, height: 1)]
        await sandbox.credit(.books1, walletID: grant.walletID)
        let reply = try await sandbox.unlock(requestID: "r", digest: BookUnlockRule.digest(of: placed), secret: grant.secret)
        try UnlockArchive(directory: h.root.appendingPathComponent("archive"))
            .add(UnlockRecord(receipt: reply.receipt, baseline: placed))

        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()

        #expect(account.acceptedEnvironments == [.production])
        #expect(account.entitlement(placed: placed, records: []) == .locked(newPhotos: 1, placed: 1, wasPaid: false))
        #expect(account.account?.environment == .production)
        #expect(account.account?.walletID != grant.walletID)
    }

    @Test func testFlightSeesItsSandboxWalletAndReceiptsOnceTheEnvironmentIsKnown() async throws {
        let h = Harness(environment: .sandbox)
        let sandbox = FakeCreditsServer(environment: .sandbox)
        let grant = try await sandbox.createWallet()
        try h.wallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: .sandbox))
        let placed = [PhotoFingerprint(id: "a", capturedAt: nil, width: 1, height: 1)]
        await sandbox.credit(.books1, walletID: grant.walletID)
        let reply = try await sandbox.unlock(requestID: "r", digest: BookUnlockRule.digest(of: placed), secret: grant.secret)
        try UnlockArchive(directory: h.root.appendingPathComponent("archive"))
            .add(UnlockRecord(receipt: reply.receipt, baseline: placed))

        let (account, _, lifecycle) = h.appStore()
        // Before AppTransaction answers: production only.
        #expect(account.entitlement(placed: placed, records: []) == .locked(newPhotos: 1, placed: 1, wasPaid: false))

        await lifecycle.launch()

        #expect(account.acceptedEnvironments == [.sandbox])
        #expect(account.entitlement(placed: placed, records: []) == .unlocked(newPhotos: 0))
    }

    // MARK: - Lifecycle

    @Test func becomingActiveRefreshesAtMostEveryThirtySeconds() async throws {
        let h = Harness()
        let (_, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        let afterLaunch = await h.server.count(.account)

        await lifecycle.becameActive()
        h.clock.advance(29)
        await lifecycle.becameActive()
        #expect(await h.server.count(.account) == afterLaunch)

        h.clock.advance(2)
        await lifecycle.becameActive()
        #expect(await h.server.count(.account) == afterLaunch + 1)
    }

    // MARK: - The book step

    @Test func theBookStepRefreshesWhenItOpensAtMostEveryThirtySeconds() async throws {
        let h = Harness()
        let (_, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        let afterLaunch = await h.server.count(.account)

        await lifecycle.followBookStep()
        #expect(await h.server.count(.account) == afterLaunch)

        h.clock.advance(31)
        await lifecycle.followBookStep()
        #expect(await h.server.count(.account) == afterLaunch + 1)
        await lifecycle.becameActive()
        #expect(await h.server.count(.account) == afterLaunch + 1)
        #expect(h.sleeps.all.isEmpty, "nothing on its way: no retries")
    }

    /// An App Store payment whose transaction could not be sent: the step
    /// sends it again with growing pauses, the last one repeating, until
    /// the server counts it.
    @Test func theBookStepSendsAnAppStorePaymentAgainUntilItIsCounted() async throws {
        let h = Harness()
        let (account, _, lifecycle) = h.appStore()
        await lifecycle.launch()
        for _ in 0..<6 { await h.server.fail(.submitAppleTransaction, .before(.unreachable)) }
        _ = try await account.buy(.books3)
        #expect(account.paymentPending)

        await lifecycle.followBookStep()

        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 3)
        #expect(h.store.finished == [1])
        #expect(h.sleeps.all == [.seconds(2), .seconds(5), .seconds(10), .seconds(20), .seconds(20), .seconds(20)])
        #expect(await h.server.count(.submitAppleTransaction) == 7)
    }

    /// The step went away: its task is cancelled and nothing is sent after.
    @Test func theBookStepStopsTryingWhenItGoesAway() async throws {
        let h = Harness()
        let front = h.appStoreFront()
        let account = h.account(storefront: front)
        let sleeps = h.sleeps, clock = h.clock
        let lifecycle = CreditsLifecycle(account: account, kind: .appStore, appStore: front, debug: false,
                                         now: { clock.now }, sleep: { delay in
                                             sleeps.record(delay)
                                             try? await Task.sleep(for: .seconds(600))
                                         })
        await lifecycle.launch()
        await h.server.setOffline(true)
        _ = try await account.buy(.books3)
        #expect(account.paymentPending)
        let requests = await h.server.requests.count

        let step = Task { await lifecycle.followBookStep() }
        await eventually { !h.sleeps.all.isEmpty }
        step.cancel()
        await step.value

        #expect(h.sleeps.all == [.seconds(2)])
        #expect(await h.server.requests.count == requests)
        #expect(account.paymentPending)
    }

    @Test func aPurchasedLinkWithBooksOnlyRefreshes() async throws {
        let h = Harness()
        let (account, lifecycle) = h.direct()
        _ = try await account.buy(.books1)
        await lifecycle.launch()
        let before = await h.server.count(.account)
        await h.server.credit(.books1, walletID: try h.walletID())

        let handled = await lifecycle.open(URL(string: "photobooks://purchased?books=99")!)

        #expect(handled)
        #expect(await h.server.count(.account) == before + 1)
        #expect(account.account?.booksLeft == 1)
        #expect(!account.paymentPending)
    }

    @Test func aPurchasedLinkWithoutAnOpenedCheckoutShowsNoPayment() async throws {
        let h = Harness()
        let grant = try await h.server.createWallet()
        try h.wallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: .production))
        let (account, lifecycle) = h.direct()

        await lifecycle.open(URL(string: "photobooks://purchased")!)

        #expect(!account.paymentPending)
        #expect(lifecycle.waitingForPayment == nil)
        #expect(h.sleeps.all.isEmpty)
    }

    @Test func afterTheCheckoutTheLinkWaitsForTheCreditsWithGrowingPauses() async throws {
        let h = Harness()
        let (account, lifecycle) = h.direct()
        let url = try #require(try await account.buy(.books3))
        #expect(h.opened.withLock { $0 } == [url])
        #expect(!account.paymentPending)

        await lifecycle.open(URL(string: "photobooks://purchased")!)
        #expect(account.paymentPending)
        await lifecycle.waitingForPayment?.value

        #expect(h.sleeps.all == [.seconds(2), .seconds(5), .seconds(10), .seconds(20)])
        #expect(account.paymentPending)

        // Stripe's message arrives late; the next refresh clears it.
        await h.server.credit(.books3, walletID: try h.walletID())
        await account.refresh()
        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 3)
    }

    @Test func theWaitStopsOnceTheCreditsArrive() async throws {
        let h = Harness()
        final class Box: Sendable { let id = Mutex<String?>(nil) }
        let server = h.server
        let wallet = Box()
        let account = h.account(storefront: h.directFront())
        // Stripe's message reaches the server during the first pause.
        let lifecycle = CreditsLifecycle(account: account, kind: .direct, appStore: nil, debug: false, sleep: { _ in
            if let id = wallet.id.withLock({ $0 }) { await server.credit(.books1, walletID: id) }
        })
        _ = try await account.buy(.books1)
        let id = try h.walletID()
        wallet.id.withLock { $0 = id }

        await lifecycle.open(URL(string: "photobooks://purchased")!)
        await lifecycle.waitingForPayment?.value

        #expect(!account.paymentPending)
        #expect(account.account?.booksLeft == 1)
    }

    @Test func otherLinksAreIgnored() async throws {
        let h = Harness()
        let (_, lifecycle) = h.direct()
        #expect(!(await lifecycle.open(URL(string: "photobooks://donated?code=x")!)))
        #expect(!(await lifecycle.open(URL(string: "https://purchased")!)))
    }

    // MARK: - Sideload

    @Test func aSideloadRefreshWithoutAWalletMakesNoRequest() async throws {
        let h = Harness()
        let (account, lifecycle) = h.direct()

        await lifecycle.launch()
        await account.refresh()
        try await account.restore()

        #expect(await h.server.requests.isEmpty)
        #expect(!account.isUnreachable)
        #expect(account.refreshError == nil)
        #expect(try h.wallets.wallet(in: .production) == nil)
    }

    @Test func theSideloadCheckoutUsesTheMacsCurrency() async throws {
        let h = Harness()
        let euro = DirectStorefront(api: h.server, locale: Locale(identifier: "fr_FR")) { _ in }
        let dollar = DirectStorefront(api: h.server, locale: Locale(identifier: "en_CA")) { _ in }
        let pound = DirectStorefront(api: h.server, locale: Locale(identifier: "en_GB")) { _ in }
        #expect(euro.currency == "EUR")
        #expect(dollar.currency == "USD")
        #expect(pound.currency == "GBP")
        let offers = try await euro.offers()
        #expect(offers.map(\.pack) == BookPack.allCases)
        #expect(offers.allSatisfy { $0.currencyCode == "EUR" })
        #expect(offers.first?.price == Decimal(string: "4.99"))
        #expect(try await dollar.offers().first?.price == Decimal(string: "5.49"))
        #expect(try await pound.offers().map(\.price) == ["4.19", "9.99", "20.99", "83.99"].map { Decimal(string: $0)! })
        #expect(try await pound.offers().allSatisfy { $0.currencyCode == "GBP" })
    }

    /// The server and Stripe name currencies in lowercase. In capitals every
    /// purchase was refused.
    @Test(arguments: [("fr_FR", "eur"), ("en_US", "usd"), ("en_GB", "gbp")])
    func theCheckoutAsksForTheCurrencyInLowercase(_ locale: String, _ expected: String) async throws {
        let bodies = Mutex<[[String: String]]>([])
        let api = HTTPCreditsAPI(store: .direct) { request in
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            bodies.withLock { $0.append(body) }
            return (Data(#"{"ok":true,"url":"https://checkout.invalid/x"}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let front = DirectStorefront(api: api, locale: Locale(identifier: locale)) { _ in }
        _ = try await front.buy(.books3, wallet: Wallet(walletID: "w", secret: "s", environment: .production))
        #expect(bodies.withLock { $0 } == [["pack": "books3", "currency": expected]])
    }

    @Test func aCheckoutPageThatIsNotHTTPSIsNeverOpened() async throws {
        struct PlainCheckout: CreditsAPI {
            let server: FakeCreditsServer
            func createWallet() async throws -> WalletGrant { try await server.createWallet() }
            func appleWallet(appTransaction: String) async throws -> WalletGrant { throw CreditsError.unreachable }
            func recoverWallet(code: String) async throws -> WalletGrant { throw CreditsError.unreachable }
            func resendRecoveryCode(email: String) async throws {}
            func account(secret: String) async throws -> Account { try await server.account(secret: secret) }
            func submitAppleTransaction(_ transaction: String, secret: String) async throws -> Account {
                throw CreditsError.unreachable
            }
            func offers() async throws -> [ServerOffer] { [] }
            func checkout(pack: BookPack, currency: String, secret: String) async throws -> URL {
                URL(string: "http://checkout.invalid/\(pack.rawValue)")!
            }
            func unlock(requestID: String, digest: String, beyondLifetime: Bool, secret: String) async throws -> UnlockReply {
                throw CreditsError.unreachable
            }
        }
        let h = Harness()
        let front = DirectStorefront(api: PlainCheckout(server: h.server)) { url in
            h.opened.withLock { $0.append(url) }
        }
        let account = h.account(storefront: front)

        await #expect(throws: CreditsError.unreachable) { try await account.buy(.books1) }
        #expect(h.opened.withLock { $0 }.isEmpty)
    }

    // MARK: - Product IDs

    @Test func theStoreKitFileHasTheFourPacksWithTheCodesIDs() throws {
        struct File: Decodable {
            struct Product: Decodable {
                let productID: String
                let type: String
                let familyShareable: Bool
            }
            let products: [Product]
            let nonRenewingSubscriptions: [Product]
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("App/PhotoBooks.storekit"))
        let products = try JSONDecoder().decode(File.self, from: data).products
        for pack in BookPack.allCases {
            let product = try #require(products.first { $0.productID == pack.appStoreProductID })
            #expect(product.type == (pack == .lifetime ? "NonConsumable" : "Consumable"))
            #expect(!product.familyShareable)
        }
        #expect(BookPack.allCases.map(\.appStoreProductID) == [
            "com.graphicMeat.PhotoBooks.books.1", "com.graphicMeat.PhotoBooks.books.3",
            "com.graphicMeat.PhotoBooks.books.10", "com.graphicMeat.PhotoBooks.lifetime"
        ])
        #expect(BookPack(appStoreProductID: "com.graphicMeat.PhotoBooks.tip.coffee") == .lifetime)
        // The tips are no longer sold.
        #expect(products.allSatisfy { !AppStoreStorefront.retiredTipProductIDs.contains($0.productID) })
        #expect(products.count == BookPack.allCases.count)
    }
}

@MainActor
private final class AccountBox {
    weak var account: CreditsAccount?
}

/// Buys while a newer read is answered first with the old balance, then
/// the server counts the purchase and the next read of the account fails.
private struct CountedOutOfOrder: Credits.Storefront {
    let server: FakeCreditsServer
    let box: AccountBox
    /// A credit is spent on another device right after the purchase is counted.
    var spendElsewhere = false
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await server.appleWallet(appTransaction: "counted") }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        let account = await MainActor.run { box.account }
        await account?.refresh()
        let reply = try await server.submitAppleTransaction("\(pack.rawValue):7", secret: wallet.secret)
        if spendElsewhere {
            _ = try await server.unlock(requestID: UUID().uuidString, digest: String(repeating: "A", count: 43),
                                        secret: wallet.secret)
        }
        await server.fail(.account, .before(.unreachable))
        return .credited(reply, transactionID: 7)
    }
}

/// The listener's refusal of transaction 7 reaches the account while
/// `buy()` is still returning "the listener is sending it".
private struct RefusedWhileBuying: Credits.Storefront {
    let server: FakeCreditsServer
    let box: AccountBox
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await server.appleWallet(appTransaction: "refused") }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        await MainActor.run { box.account?.paymentRefused(7, .server("not_verified")) }
        return .paidBeingSent(transactionID: 7)
    }
}
