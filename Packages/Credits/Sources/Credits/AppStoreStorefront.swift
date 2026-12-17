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

    public init?(appStoreProductID: String) {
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

    #if DEBUG
    /// What `FakeCreditsServer` reads: `<pack>:<transaction id>`.
    public static let fakeServerFormat: Encode = { transaction, pack in "\(pack.rawValue):\(transaction.id)" }
    #endif

    public var kind: StoreKind { .appStore }

    private let api: any CreditsAPI
    private let transactions: any AppStoreTransactions
    private let encode: Encode
    private let otherTransaction: @Sendable (_ productID: String, _ revoked: Bool) async -> Void

    private struct State {
        var started = false
        /// Transactions being sent right now, so two paths never send one twice at once.
        var sending: Set<UInt64> = []
    }

    private let state = Mutex(State())

    /// - Parameter otherTransaction: Called for a transaction that is not a
    ///   pack (the old tips), right before it is finished. It is never sent
    ///   to the server.
    public init(api: any CreditsAPI, transactions: any AppStoreTransactions,
                encode: @escaping Encode = AppStoreStorefront.signedTransaction,
                otherTransaction: @escaping @Sendable (_ productID: String, _ revoked: Bool) async -> Void = { _, _ in }) {
        self.api = api
        self.transactions = transactions
        self.encode = encode
        self.otherTransaction = otherTransaction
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

    /// Nil when it cannot be read now.
    public func environment() async -> StoreEnvironment? {
        try? await transactions.appTransaction(refresh: false).environment
    }

    /// Throws only before any money was taken. Once StoreKit took it, every
    /// failure returns `.paid` and leaves the transaction unfinished, to be
    /// sent again at the next refresh or launch: a throw here could make the
    /// caller start a second purchase.
    public func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        guard let token = UUID(uuidString: wallet.walletID) else { throw CreditsError.server("bad_request") }
        switch try await transactions.purchase(pack.appStoreProductID, appAccountToken: token) {
        case .cancelled:
            return .cancelled
        case .pending:
            return .pending
        case .purchased(let transaction):
            guard claim(transaction.id) else { return .paid }
            defer { release(transaction.id) }
            do {
                let account = try await api.submitAppleTransaction(encode(transaction, pack), secret: wallet.secret)
                await transaction.finish()
                return .credited(account)
            } catch {
                return .paid
            }
        }
    }

    /// Once per app, however often it is called: sends unfinished
    /// transactions and a lifetime pack from `currentEntitlements`, then
    /// listens to `Transaction.updates` for good. Returns the first pass, so
    /// a caller can wait for it.
    @MainActor @discardableResult
    public func start(account: CreditsAccount) -> Task<Void, Never>? {
        let first = state.withLock { state in
            defer { state.started = true }
            return !state.started
        }
        guard first else { return nil }
        let updates = transactions.updates()
        Task {
            for await transaction in updates {
                await self.handle(transaction, account: account)
            }
        }
        return Task {
            await self.submitUnfinished(to: account)
            for transaction in await self.transactions.currentEntitlements()
            where BookPack(appStoreProductID: transaction.productID) == .lifetime {
                await self.handle(transaction, account: account)
            }
        }
    }

    /// Sends every unfinished transaction again. Called at launch and at every refresh.
    @MainActor
    public func submitUnfinished(to account: CreditsAccount) async {
        for transaction in await transactions.unfinished() {
            await handle(transaction, account: account)
        }
    }

    /// A pack (refunds too) goes to the server and is finished once counted.
    /// Anything else is only finished.
    @MainActor
    private func handle(_ transaction: StoreTransaction, account: CreditsAccount) async {
        guard claim(transaction.id) else { return }
        defer { release(transaction.id) }
        guard let pack = BookPack(appStoreProductID: transaction.productID) else {
            await otherTransaction(transaction.productID, transaction.isRevoked)
            await transaction.finish()
            return
        }
        do {
            _ = try await account.submitAppStoreTransaction(encode(transaction, pack))
            await transaction.finish()
        } catch {
            // Stays unfinished; sent again at the next refresh or launch.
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
        let environment: StoreEnvironment? = switch result.unsafePayloadValue.environment {
        case .production: .production
        case .sandbox: .sandbox
        case .xcode: .xcode
        default: nil
        }
        return AppTransactionInfo(signed: result.jwsRepresentation, environment: environment)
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
