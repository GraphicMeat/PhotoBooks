import Foundation
import StoreKit
import Synchronization

extension BookPack {
    /// The App Store product, the same IDs as the server's `packs.js`.
    public var appStoreProductID: String {
        switch self {
        case .books1: "com.graphicMeat.PhotoBooks.books.1"
        case .books3: "com.graphicMeat.PhotoBooks.books.3"
        case .books10: "com.graphicMeat.PhotoBooks.books.10"
        case .lifetime: "com.graphicMeat.PhotoBooks.lifetime"
        }
    }

    /// What a purchase of this product gives. An old tip gives lifetime.
    public init?(appStoreProductID: String) {
        if AppStoreStorefront.retiredTipProductIDs.contains(appStoreProductID) {
            self = .lifetime
            return
        }
        guard let pack = Self.allCases.first(where: { $0.appStoreProductID == appStoreProductID }) else { return nil }
        self = pack
    }
}

/// Where StoreKit says this copy of the app came from.
public enum StoreEnvironment: Sendable {
    case production, sandbox, xcode
}

/// One App Store transaction, as much of it as the storefront needs.
public struct StoreTransaction: Sendable {
    public var id: UInt64
    public var productID: String
    /// The signed transaction, whether StoreKit verified it or not: the
    /// server decides.
    public var signed: String
    /// Refunded or revoked.
    public var isRevoked: Bool
    public var finish: @Sendable () async -> Void

    public init(id: UInt64, productID: String, signed: String, isRevoked: Bool,
                finish: @escaping @Sendable () async -> Void) {
        self.id = id
        self.productID = productID
        self.signed = signed
        self.isRevoked = isRevoked
        self.finish = finish
    }
}

public enum StorePurchase: Sendable {
    /// The money was taken.
    case purchased(StoreTransaction)
    /// Ask to Buy: nothing is paid yet.
    case pending
    case cancelled
}

public struct StoreProduct: Sendable {
    public var id: String
    public var price: Decimal
    public var currencyCode: String
    public var displayPrice: String

    public init(id: String, price: Decimal, currencyCode: String, displayPrice: String) {
        self.id = id
        self.price = price
        self.currencyCode = currencyCode
        self.displayPrice = displayPrice
    }
}

/// The signed app transaction: proof of which Apple account owns this copy.
public struct AppTransactionInfo: Sendable {
    public var signed: String
    /// Nil when StoreKit reports an environment this app does not know.
    public var environment: StoreEnvironment?

    public init(signed: String, environment: StoreEnvironment?) {
        self.signed = signed
        self.environment = environment
    }
}

/// StoreKit behind a protocol, so tests never touch the real store.
public protocol AppStoreTransactions: Sendable {
    func products(_ ids: [String]) async throws -> [StoreProduct]
    func purchase(_ productID: String, appAccountToken: UUID) async throws -> StorePurchase
    /// `AppTransaction.shared`, or with `refresh` `AppTransaction.refresh()`,
    /// which may ask for the Apple account password.
    func appTransaction(refresh: Bool) async throws -> AppTransactionInfo
    func unfinished() async -> [StoreTransaction]
    func currentEntitlements() async -> [StoreTransaction]
    /// `Transaction.all`: with `SKIncludeConsumableInAppPurchaseHistory` in
    /// the Info.plist, finished consumables too.
    func history() async -> [StoreTransaction]
    /// `Transaction.updates`. Each call is a new listener.
    func updates() -> AsyncStream<StoreTransaction>
}

/// The App Store build's storefront. The wallet comes from the Apple
/// account's app transaction, purchases carry the wallet ID as their app
/// account token, and a transaction is finished only after the server
/// confirmed it. The app itself never grants anything.
public final class AppStoreStorefront: Storefront {
    public typealias Encode = @Sendable (StoreTransaction, BookPack) -> String

    /// What the real server reads: the signed transaction.
    public static let signedTransaction: Encode = { transaction, _ in transaction.signed }

    public var kind: StoreKind { .appStore }

    private let api: any CreditsAPI
    private let transactions: any AppStoreTransactions
    private let encode: Encode

    private struct State {
        var started = false
        /// Transactions being sent right now, so two paths never send one twice at once.
        var sending: Set<UInt64> = []
        /// Definitely refused by the server since launch: never finished, and
        /// sent again only at the next launch or from a restore.
        var refused: Set<UInt64> = []
        /// `Transaction.updates`, subscribed by `listenForUpdates()` and
        /// not handled yet.
        var updates: AsyncStream<StoreTransaction>?
    }

    /// Server answers that mean it will not count this transaction as sent.
    /// Every other failure is temporary.
    static let definiteRefusals: Set<String> = ["not_verified", "environment_mismatch", "bad_request"]

    static func isDefiniteRefusal(_ error: CreditsError) -> Bool {
        if case .server(let code) = error { return definiteRefusals.contains(code) }
        return false
    }

    private let state = Mutex(State())

    /// The six tips sold before book credits. Whoever bought one has
    /// lifetime: they are sent like a lifetime purchase, refunds too.
    public static let retiredTipProductIDs: Set<String> = Set(
        ["coffee", "burger", "steak", "bbq", "brisket", "feast"].map { "com.graphicMeat.PhotoBooks.tip.\($0)" })

    /// Products that are neither a pack nor an old tip are left alone:
    /// unfinished and unsent.
    public init(api: any CreditsAPI, transactions: any AppStoreTransactions,
                encode: @escaping Encode = AppStoreStorefront.signedTransaction) {
        self.api = api
        self.transactions = transactions
        self.encode = encode
    }

    public func offers() async throws -> [PackOffer] {
        let products = try await transactions.products(BookPack.allCases.map(\.appStoreProductID))
        return BookPack.allCases.compactMap { pack in
            guard let product = products.first(where: { $0.id == pack.appStoreProductID }) else { return nil }
            return PackOffer(pack: pack, price: product.price, currencyCode: product.currencyCode,
                             displayPrice: product.displayPrice)
        }
    }

    public func obtainWallet() async throws -> WalletGrant {
        try await api.appleWallet(appTransaction: transactions.appTransaction(refresh: false).signed)
    }

    /// For a restore the user started: may ask for the Apple account password.
    public func restoreWallet() async throws -> WalletGrant {
        try await api.appleWallet(appTransaction: transactions.appTransaction(refresh: true).signed)
    }

    /// The environment of an app transaction, only when StoreKit verified
    /// it: an unverified one could otherwise switch a release build to
    /// sandbox. Nil stays production.
    public static func storeEnvironment(_ environment: AppStore.Environment, verified: Bool) -> StoreEnvironment? {
        guard verified else { return nil }
        return switch environment {
        case .production: .production
        case .sandbox: .sandbox
        case .xcode: .xcode
        default: nil
        }
    }

    /// Nil when it cannot be read now.
    public func environment() async -> StoreEnvironment? {
        try? await transactions.appTransaction(refresh: false).environment
    }

    /// Throws only before any money was taken. Once StoreKit took it, every
    /// failure leaves the transaction unfinished and returns, with its ID,
    /// `.refused` for a definite refusal and `.paid` otherwise (sent again at
    /// the next refresh or launch): a throw here could make the caller start
    /// a second purchase.
    public func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        guard let token = UUID(uuidString: wallet.walletID) else { throw CreditsError.server("bad_request") }
        switch try await transactions.purchase(pack.appStoreProductID, appAccountToken: token) {
        case .cancelled:
            return .cancelled
        case .pending:
            return .pending
        case .purchased(let transaction):
            // Being sent by the listener: it reports the outcome.
            guard claim(transaction.id) else { return .paidBeingSent(transactionID: transaction.id) }
            defer { release(transaction.id) }
            do {
                let account = try await api.submitAppleTransaction(encode(transaction, pack), secret: wallet.secret)
                await transaction.finish()
                state.withLock { _ = $0.refused.remove(transaction.id) }
                return .credited(account, transactionID: transaction.id)
            } catch let error as CreditsError where Self.isDefiniteRefusal(error) {
                state.withLock { _ = $0.refused.insert(transaction.id) }
                return .refused(error, transactionID: transaction.id)
            } catch {
                // Awaited again: the next refresh sends it, even after an
                // earlier refusal.
                state.withLock { _ = $0.refused.remove(transaction.id) }
                return .paid(transactionID: transaction.id)
            }
        }
    }

    /// Subscribes to `Transaction.updates` without handling anything yet:
    /// what arrives is kept until `start(account:)`. Called at launch before
    /// anything waits (the app transaction can be slow), so an Ask to Buy
    /// approval or a refund is never left for the next launch. Once per app.
    public func listenForUpdates() {
        state.withLock { state in
            guard !state.started, state.updates == nil else { return }
            state.updates = transactions.updates()
        }
    }

    /// Once per app, however often it is called: sends unfinished
    /// transactions, a lifetime pack from `currentEntitlements` and old tips
    /// from the purchase history, then
    /// listens to `Transaction.updates` for good. Returns the first pass, so
    /// a caller can wait for it.
    @MainActor @discardableResult
    public func start(account: CreditsAccount) -> Task<Void, Never>? {
        let (first, subscribed) = state.withLock { state in
            defer {
                state.started = true
                state.updates = nil
            }
            return (!state.started, state.updates)
        }
        guard first else { return nil }
        let updates = subscribed ?? transactions.updates()
        Task {
            for await transaction in updates {
                await self.handle(transaction, account: account, unfinished: true, retryingRefused: false)
            }
        }
        return Task {
            await self.submitUnfinished(to: account, retryingRefused: false)
            for transaction in await self.transactions.currentEntitlements()
            where BookPack(appStoreProductID: transaction.productID) == .lifetime {
                await self.handle(transaction, account: account, unfinished: false, retryingRefused: false)
            }
            await self.submitOldTips(to: account, retryingRefused: false)
        }
    }

    /// Sends every unfinished transaction again: at launch and at every
    /// refresh, skipping ones the server refused since launch, and with
    /// `retryingRefused` (a restore the user started) those too.
    @MainActor
    public func submitUnfinished(to account: CreditsAccount, retryingRefused: Bool) async {
        for transaction in await transactions.unfinished() {
            await handle(transaction, account: account, unfinished: true, retryingRefused: retryingRefused)
        }
        if retryingRefused { await submitOldTips(to: account, retryingRefused: true) }
    }

    /// Tips were finished when they were bought, so only the history has
    /// them. The server counts each once, however often it is sent.
    @MainActor
    private func submitOldTips(to account: CreditsAccount, retryingRefused: Bool) async {
        for transaction in await transactions.history()
        where Self.retiredTipProductIDs.contains(transaction.productID) {
            await handle(transaction, account: account, unfinished: false, retryingRefused: retryingRefused)
        }
    }

    /// A pack (refunds too) goes to the server and is finished once counted.
    /// Anything else is left alone.
    /// - Parameter unfinished: StoreKit still holds it as unpaid-out, so a
    ///   temporary failure shows the payment as on its way.
    @MainActor
    private func handle(_ transaction: StoreTransaction, account: CreditsAccount,
                        unfinished: Bool, retryingRefused: Bool) async {
        guard claim(transaction.id) else { return }
        defer { release(transaction.id) }
        guard let pack = BookPack(appStoreProductID: transaction.productID) else { return }
        if !retryingRefused, state.withLock({ $0.refused.contains(transaction.id) }) { return }
        do {
            _ = try await account.submitAppStoreTransaction(encode(transaction, pack),
                                                            isPayment: !transaction.isRevoked)
            await transaction.finish()
            state.withLock { _ = $0.refused.remove(transaction.id) }
            account.paymentCounted(transaction.id)
        } catch {
            // Never finished: a refusal can come from a temporary failure of
            // Apple's check on the server.
            let refusal = (error as? CreditsError).flatMap { Self.isDefiniteRefusal($0) ? $0 : nil }
            if refusal != nil { state.withLock { _ = $0.refused.insert(transaction.id) } }
            if transaction.isRevoked {
                // A refund is no payment to wait for or to report.
                account.paymentForgotten(transaction.id)
            } else if let refusal {
                account.paymentRefused(transaction.id, refusal)
            } else if unfinished {
                // Awaited again: the next refresh sends it, even after an
                // earlier refusal.
                state.withLock { _ = $0.refused.remove(transaction.id) }
                account.paymentAwaited(transaction.id)
            }
        }
    }

    private func claim(_ id: UInt64) -> Bool {
        state.withLock { $0.sending.insert(id).inserted }
    }

    private func release(_ id: UInt64) {
        _ = state.withLock { $0.sending.remove(id) }
    }
}

/// The real StoreKit 2.
public struct StoreKitTransactions: AppStoreTransactions {
    public init() {}

    public func products(_ ids: [String]) async throws -> [StoreProduct] {
        try await Product.products(for: ids).map {
            StoreProduct(id: $0.id, price: $0.price, currencyCode: $0.priceFormatStyle.currencyCode,
                         displayPrice: $0.displayPrice)
        }
    }

    public func purchase(_ productID: String, appAccountToken: UUID) async throws -> StorePurchase {
        guard let product = try await Product.products(for: [productID]).first else {
            throw CreditsError.unreachable
        }
        switch try await product.purchase(options: [.appAccountToken(appAccountToken)]) {
        case .success(let result): return .purchased(Self.transaction(result))
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    public func appTransaction(refresh: Bool) async throws -> AppTransactionInfo {
        let result = refresh ? try await AppTransaction.refresh() : try await AppTransaction.shared
        let verified = if case .verified = result { true } else { false }
        // The signed form goes to the server either way; the environment only
        // when verified.
        return AppTransactionInfo(
            signed: result.jwsRepresentation,
            environment: AppStoreStorefront.storeEnvironment(result.unsafePayloadValue.environment, verified: verified))
    }

    public func unfinished() async -> [StoreTransaction] {
        var found: [StoreTransaction] = []
        for await result in Transaction.unfinished { found.append(Self.transaction(result)) }
        return found
    }

    public func currentEntitlements() async -> [StoreTransaction] {
        var found: [StoreTransaction] = []
        for await result in Transaction.currentEntitlements { found.append(Self.transaction(result)) }
        return found
    }

    public func history() async -> [StoreTransaction] {
        var found: [StoreTransaction] = []
        for await result in Transaction.all { found.append(Self.transaction(result)) }
        return found
    }

    public func updates() -> AsyncStream<StoreTransaction> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates { continuation.yield(Self.transaction(result)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Verified or not, the signed form goes to the server.
    private static func transaction(_ result: VerificationResult<Transaction>) -> StoreTransaction {
        let transaction = result.unsafePayloadValue
        return StoreTransaction(id: transaction.id, productID: transaction.productID,
                                signed: result.jwsRepresentation, isRevoked: transaction.revocationDate != nil,
                                finish: { await transaction.finish() })
    }
}
