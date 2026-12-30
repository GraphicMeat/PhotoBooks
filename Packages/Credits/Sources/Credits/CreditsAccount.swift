import Foundation
import Observation

/// A price the storefront shows for a pack.
public struct PackOffer: Equatable, Sendable {
    public var pack: BookPack
    public var price: Decimal
    public var currencyCode: String
    public var displayPrice: String

    public init(pack: BookPack, price: Decimal, currencyCode: String, displayPrice: String) {
        self.pack = pack
        self.price = price
        self.currencyCode = currencyCode
        self.displayPrice = displayPrice
    }
}

/// How a purchase ended.
public enum BuyResult: Equatable, Sendable {
    /// Paid, and the server already counts it.
    /// With the transaction counted, when the store has one.
    case credited(Account, transactionID: UInt64?)
    /// The store took the payment, but the server has not confirmed it yet.
    /// With a transaction ID it is awaited until that transaction is
    /// counted; without one, until the balance shows more credits.
    case paid(transactionID: UInt64?)
    /// Paid, and another path (the transaction listener) is sending this
    /// transaction and reports how it ends. Never overrides a refusal or a
    /// count already recorded.
    case paidBeingSent(transactionID: UInt64)
    /// The store took the payment and the server definitely refused it
    /// (`not_verified`, `environment_mismatch`, `bad_request`). Nothing is
    /// granted and the transaction stays unfinished.
    case refused(CreditsError, transactionID: UInt64)
    /// Pay on this page in the browser, which the storefront opened. Nothing
    /// is paid yet.
    case openURL(URL)
    /// Waiting for approval (Ask to Buy). Nothing is paid yet.
    case pending
    case cancelled
}

/// Where packs are bought and where a wallet comes from: the App Store, or
/// the website's checkout for the sideload build.
public protocol Storefront: Sendable {
    var kind: StoreKind { get }
    func offers() async throws -> [PackOffer]
    /// The App Store build gets its Apple account's wallet (the same one on
    /// every device, with a new secret). The sideload build gets a new, empty one.
    func obtainWallet() async throws -> WalletGrant
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult
    /// The wallet again, for a restore the user started. The App Store build
    /// may ask for the Apple account password here, and only here.
    func restoreWallet() async throws -> WalletGrant
    /// Sends payments the store holds but the server has not confirmed yet:
    /// at every refresh, and with `retryingRefused` from a restore the user
    /// started. The App Store build sends its unfinished transactions; other
    /// storefronts have none.
    @MainActor func submitUnfinished(to account: CreditsAccount, retryingRefused: Bool) async
}

extension Storefront {
    public func restoreWallet() async throws -> WalletGrant {
        try await obtainWallet()
    }

    @MainActor public func submitUnfinished(to account: CreditsAccount, retryingRefused: Bool) async {}
}

/// May this book be exported without sponsor pages?
public enum BookEntitlement: Equatable, Sendable {
    /// A receipt covers it. `newPhotos` = photos added since it was paid for.
    case unlocked(newPhotos: Int)
    /// A valid lifetime pass covers this photo book.
    case unlimited
    /// `wasPaid`: a receipt for this book exists, but too many photos are new.
    /// `creditsPaid`: already spent on this same book, which costs more now.
    case locked(newPhotos: Int, placed: Int, wasPaid: Bool, creditsPaid: Int = 0, creditsNeeded: Int = 1)
}

public enum UnlockError: Error, Equatable, Sendable {
    /// A book with no placed photos is never unlocked.
    case emptyBook
    /// The server's receipt does not verify for the baseline that was sent.
    case invalidReceipt
}

/// The buyer's credits: balance, which books may be exported clean, and
/// spending a credit on a book. It never charges twice for one book: every
/// unlock request is saved to disk before it is sent and sent again with the
/// same ID until the server answers.
@MainActor @Observable
public final class CreditsAccount {
    /// The last account the server reported, also while offline.
    public private(set) var account: Account?
    /// When `account` was last received from the server.
    public private(set) var updatedAt: Date?
    /// The last refresh could not reach the server (no network, timeout,
    /// 5xx, `rate_limited`, `not_configured`, or no wallet could be read or
    /// obtained for those reasons). `account` still shows the last known state.
    public private(set) var isUnreachable = false
    /// Why the last refresh failed; nil after a success. A definite answer such
    /// as `.server("unauthorized")` is here with `isUnreachable` false, so the
    /// sideload build can ask for the recovery code instead.
    public private(set) var refreshError: CreditsError?
    /// The money was paid but its credits have not arrived yet. App Store
    /// payments are tracked by transaction until each is counted; a website
    /// payment (no transaction ID) clears when the account shows more credits
    /// than when its checkout opened, or becomes unlimited.
    public private(set) var paymentPending = false
    /// A store payment the server definitely refused, the latest one while
    /// any is refused, so the buyer can contact support. Cleared when every
    /// refused payment is counted (a restore sends them again).
    public private(set) var paymentProblem: CreditsError?
    /// A purchase is running. Only one starts at a time in the whole app,
    /// whichever window asks: `buy` does nothing meanwhile.
    public private(set) var isBuying = false
    /// A restore or a recovery runs: it may change this device's
    /// wallet. Purchases and unlocks wait (they throw `CreditsBusy`).
    public private(set) var isChangingWallet = false
    /// An unlock runs.
    public private(set) var isUnlocking = false
    /// Restore and recovery may start: nothing else that changes or
    /// spends the wallet runs in the whole app. Refreshes and store
    /// deliveries never count.
    public var mayChangeWallet: Bool { !isChangingWallet && !isBuying && !isUnlocking }

    private let api: any CreditsAPI
    private let storefront: any Storefront
    private let wallets: any WalletStoring
    private let archive: UnlockArchive
    // Observed: entitlement() reads it; accept(_:) replaces it.
    private var verifier: ReceiptVerifier
    private let directory: URL
    private let now: @Sendable () -> Date

    // Observed: entitlement() and hasPendingUnlock(for:) read these.
    private var wallet: Wallet?
    private var archivedRecords: [VerifiedRecord]
    private var pendingRequests: [PendingUnlock] = []
    @ObservationIgnored private var walletTask: Task<Wallet, Error>?
    @ObservationIgnored private var inFlight: [String: (pending: PendingUnlock, task: Task<UnlockRecord, Error>)] = [:]
    /// Validity of the books' own records, checked once per record.
    @ObservationIgnored private var ownReceipts: [UnlockRecord: ReceiptVerifier.Receipt?] = [:]
    /// Receipt signature checks made since init. Internal, for tests.
    @ObservationIgnored private(set) var receiptVerifications = 0
    /// Order of requests sent, and the newest one whose reply was applied.
    @ObservationIgnored private var lastSerial = 0
    @ObservationIgnored private var lastAppliedSerial = 0
    /// The account when the payment was made; `paymentPending` clears once a
    /// reply shows more credits than this, or unlimited. Nil: compare with
    /// the previous reply (Task 6 sets the flag directly).
    @ObservationIgnored private var paymentBaseline: Account?
    /// A payment without a transaction ID awaits a higher balance.
    @ObservationIgnored private var balancePending = false
    /// Store transactions paid and not yet counted.
    @ObservationIgnored private var awaitedPayments: Set<UInt64> = []
    /// Store purchases the server refused, oldest first.
    @ObservationIgnored private var refusedPayments: [(id: UInt64, error: CreditsError)] = []
    /// Counted since launch; never awaited again, whatever order the
    /// purchase and `Transaction.updates` report it in.
    @ObservationIgnored private var countedPayments: Set<UInt64> = []
    /// A store payment was counted, but the balance shown does not include
    /// it yet: its reply came after a newer one and reading again failed.
    /// Pending until a reply to a request sent after this serial is applied,
    /// which always includes it.
    @ObservationIgnored private var countedUnreadAfter: Int?
    /// The account when this app last opened a checkout page, until the
    /// `photobooks://purchased` link that follows it.
    @ObservationIgnored private var openedCheckout: OpenedCheckout?

    private struct VerifiedRecord {
        let record: UnlockRecord
        let receipt: ReceiptVerifier.Receipt
    }

    private struct OpenedCheckout {
        let account: Account?
    }

    private enum ApplyOutcome {
        case applied
        /// A newer reply was applied already; the wallet is the same.
        case outOfOrder
        /// The wallet was replaced since the request was sent.
        case otherWallet
    }

    /// Which wallet secret a request was sent with, and in what order.
    private struct Sent {
        let secret: String
        let serial: Int
    }

    /// Server refusals from the unlock call that mean the request was not
    /// applied and never will be. Any other failure keeps the pending request.
    nonisolated private static let definiteRefusals: Set<String> = [
        "bad_request", "no_credits", "environment_mismatch", "invalid_code",
        "request_conflict", "already_unlimited", "not_verified"
    ]

    /// - Parameters:
    ///   - directory: This build's folder for pending unlock requests and the
    ///     cached account (`stateDirectory(in:store:debug:)`). It never holds
    ///     a secret.
    ///   - verifier: Its accepted environments also decide which stored wallet
    ///     is used: a production-only build ignores a sandbox wallet.
    public init(api: any CreditsAPI, storefront: any Storefront, wallets: any WalletStoring,
                archive: UnlockArchive, verifier: ReceiptVerifier, directory: URL,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.api = api
        self.storefront = storefront
        self.wallets = wallets
        self.archive = archive
        self.verifier = verifier
        self.directory = directory
        self.now = now
        // Only valid receipts are kept, so entitlement() never checks them again.
        archivedRecords = Self.verified(archive.records(), verifier)
        wallet = try? Self.storedWallet(in: wallets, accepted: verifier.accepted)
        pendingRequests = Self.loadPendingRequests(in: directory.appendingPathComponent("pending-unlocks", isDirectory: true))
        loadCache()
    }

    /// Changes which environments this build accepts, for the App Store build
    /// once `AppTransaction` told it where it runs. The wallet, the archived
    /// receipts and the cached account follow at once, so TestFlight and App
    /// Review see their sandbox ones and a production build never does.
    /// Meant for launch, before the first server call: replies to requests
    /// sent with a wallet replaced here are dropped.
    public func accept(_ environments: Set<CreditsEnvironment>) {
        guard environments != verifier.accepted else { return }
        verifier = ReceiptVerifier(publicKey: verifier.publicKey, accepted: environments)
        ownReceipts = [:]
        archivedRecords = Self.verified(archive.records(), verifier)
        wallet = try? Self.storedWallet(in: wallets, accepted: environments)
        account = nil
        updatedAt = nil
        loadCache()
    }

    /// One build's folder for its pending unlock requests and cached
    /// account, inside the shared credits folder: `appstore` or `direct`,
    /// plus `.debug`, like its Keychain service. Both Mac builds share one
    /// container but each has its own wallet; receipts stay shared.
    public static func stateDirectory(in credits: URL, store: StoreKind, debug: Bool) -> URL {
        credits.appendingPathComponent(KeychainWalletStore.buildName(store: store, debug: debug), isDirectory: true)
    }

    /// Which environments are accepted now.
    public var acceptedEnvironments: Set<CreditsEnvironment> { verifier.accepted }

    /// Only the stored wallet's own account: never one another wallet left.
    private func loadCache() {
        if let wallet, let data = try? Data(contentsOf: cacheURL),
           let cached = try? CreditsJSON.decoder.decode(CachedAccount.self, from: data),
           cached.account.walletID == wallet.walletID,
           verifier.accepted.contains(cached.account.environment) {
            account = cached.account
            updatedAt = cached.updatedAt
        }
    }

    // MARK: - Entitlement

    /// Decides from the pass and the receipts alone, without the network.
    /// `records` are the book's own; the archive's are added here.
    public func entitlement(placed: [PhotoFingerprint], records: [UnlockRecord],
                            price: BookPrice = .photoBook) -> BookEntitlement {
        if price == .photoBook, let wallet, let pass = wallet.pass,
           verifier.passIsValid(pass, walletID: wallet.walletID, now: now()) {
            return .unlimited
        }
        let own = verifiedOwn(records)
        let placedCount = Set(placed.map(\.id)).count
        guard placedCount > 0 else {
            return .locked(newPhotos: 0, placed: 0, wasPaid: !own.isEmpty, creditsNeeded: price.credits)
        }

        let covering = Self.covering(placed, own + archivedRecords)
        let needed = missing(covering, placed, price: price).count
        if let lowest = covering.map({ Self.newPhotos(placed, $0) }).min() {
            if needed == 0 { return .unlocked(newPhotos: lowest) }
            return .locked(newPhotos: lowest, placed: placedCount, wasPaid: false,
                           creditsPaid: price.credits - needed, creditsNeeded: needed)
        }

        // The archive holds receipts of every book: one belongs to this book
        // only if it shares at least one photo with it.
        let paidCounts = own.map { Self.newPhotos(placed, $0) }
            + archivedRecords.map { Self.newPhotos(placed, $0) }.filter { $0 < placedCount }
        return .locked(newPhotos: paidCounts.min() ?? placedCount, placed: placedCount, wasPaid: !paidCounts.isEmpty,
                       creditsNeeded: needed)
    }

    /// The numbers of the credits still to spend on this book, in order;
    /// empty once it is paid. Lifetime is not looked at here.
    public func missingCredits(placed: [PhotoFingerprint], records: [UnlockRecord], price: BookPrice) -> [Int] {
        missing(Self.covering(placed, verifiedOwn(records) + archivedRecords), placed, price: price)
    }

    private func missing(_ covering: [VerifiedRecord], _ placed: [PhotoFingerprint], price: BookPrice) -> [Int] {
        // A request without an answer may be paid already: it comes first,
        // whatever the book cost when it was sent.
        let received = Set(covering.map(\.receipt.credit))
        let unanswered = ownPendingRequests
            .filter { BookUnlockRule.isSameBook(placed: placed, baseline: $0.baseline) && !received.contains($0.number) }
            .map(\.number).sorted()
        if price == .photoBook { return covering.isEmpty ? [unanswered.first ?? 1] : [] }
        // Only credits really spent count here, never one Lifetime gave for
        // free. An older receipt does not say: credit 1 may have been free.
        let paid = Set(covering.filter { $0.receipt.wasPaid ?? ($0.receipt.credit > 1 || account?.unlimited == nil) }
            .map(\.receipt.credit))
        let unpaid = (2...BookPrice.lastCreditNumber).filter { !paid.contains($0) && !unanswered.contains($0) }
        return Array((unanswered + unpaid).prefix(max(0, price.credits - paid.count)))
    }

    private static func covering(_ placed: [PhotoFingerprint], _ records: [VerifiedRecord]) -> [VerifiedRecord] {
        records.filter { BookUnlockRule.isSameBook(placed: placed, baseline: $0.record.baseline) }
    }

    private static func newPhotos(_ placed: [PhotoFingerprint], _ verified: VerifiedRecord) -> Int {
        BookUnlockRule.newPhotoCount(placed: placed, baseline: verified.record.baseline)
    }

    private static func verified(_ records: [UnlockRecord], _ verifier: ReceiptVerifier) -> [VerifiedRecord] {
        records.compactMap { record in
            verifier.receipt(of: record).map { VerifiedRecord(record: record, receipt: $0) }
        }
    }

    private func verifiedOwn(_ records: [UnlockRecord]) -> [VerifiedRecord] {
        records.compactMap { record in
            if let known = ownReceipts[record] { return known.map { VerifiedRecord(record: record, receipt: $0) } }
            receiptVerifications += 1
            let receipt = verifier.receipt(of: record)
            ownReceipts[record] = .some(receipt)
            return receipt.map { VerifiedRecord(record: record, receipt: $0) }
        }
    }

    // MARK: - Server calls

    /// Reads the balance, after sending again any store payment the server
    /// has not confirmed. Never spends and never resends pending unlocks. The
    /// sideload build without a stored wallet makes no request: its first
    /// wallet is made when the user starts a purchase.
    public func refresh() async {
        guard mayUseWallet() else { return }
        await storefront.submitUnfinished(to: self, retryingRefused: false)
        do {
            let (account, sent) = try await authorized { [api] wallet in try await api.account(secret: wallet.secret) }
            isUnreachable = false
            refreshError = nil
            apply(account, from: sent)
        } catch {
            let answer = error as? CreditsError
            switch answer {
            case .server(let code)? where code != "rate_limited" && code != "not_configured":
                isUnreachable = false
                refreshError = answer
            default:
                isUnreachable = true
                refreshError = answer ?? .unreachable
            }
        }
    }

    /// True when a saved unlock request for the same book is waiting for its
    /// answer, for example after a lost reply. Calling `unlock(placed:)` then
    /// finishes it, free if the server already used the credit. Requests are
    /// never resent on their own: one that never reached the server would
    /// spend a credit after the user chose the free export.
    public func hasPendingUnlock(for placed: [PhotoFingerprint]) -> Bool {
        ownPendingRequests.contains { BookUnlockRule.isSameBook(placed: placed, baseline: $0.baseline) }
    }

    /// The archived receipts that cover these photos, for each credit the one
    /// with the fewest new photos. Read-only: lets a book file that lost its
    /// receipts get them back from the archive.
    public func archivedRecords(covering placed: [PhotoFingerprint]) -> [UnlockRecord] {
        Dictionary(grouping: Self.covering(placed, archivedRecords), by: \.receipt.credit)
            .sorted { $0.key < $1.key }
            .compactMap { $0.value.min { Self.newPhotos(placed, $0) < Self.newPhotos(placed, $1) }?.record }
    }

    /// True when the book's own `records` alone verify and pay for these
    /// photos. Uses the same cached check as `entitlement`.
    public func ownRecordsCover(_ placed: [PhotoFingerprint], records: [UnlockRecord],
                                price: BookPrice = .photoBook) -> Bool {
        missing(Self.covering(placed, verifiedOwn(records)), placed, price: price).isEmpty
    }

    /// Spends a credit (or none, for an unlimited wallet) on these photos and
    /// returns the receipt with the baseline it was paid for. The record is in
    /// the archive before this returns, unless writing the archive failed.
    /// - Parameter credit: its number from `missingCredits`. Number 1 is free
    ///   for an unlimited wallet, the others never are.
    public func unlock(placed: [PhotoFingerprint], credit: Int = 1) async throws -> UnlockRecord {
        try await unlock(placed: placed, credit: credit, saving: true)
    }

    /// Lifetime: gives a book a receipt without spending a credit. Reads the
    /// account first and sends the unlock only when that reply says
    /// unlimited, so a lifetime refunded since the last refresh never spends
    /// a pack credit. Its request is never saved: offline nothing is sent,
    /// and a lost reply leaves nothing that asks to be finished (sending
    /// the same photos again costs nothing). Nil when the account is not
    /// unlimited or could not be read.
    public func unlockWithLifetime(placed: [PhotoFingerprint]) async throws -> UnlockRecord? {
        guard !placed.isEmpty else { throw UnlockError.emptyBook }
        await refresh()
        guard refreshError == nil, account?.unlimited != nil else { return nil }
        return try await unlock(placed: placed, credit: 1, saving: false)
    }

    /// - Parameter saving: write a new request to disk before sending it.
    private func unlock(placed: [PhotoFingerprint], credit: Int, saving: Bool) async throws -> UnlockRecord {
        guard !placed.isEmpty else { throw UnlockError.emptyBook }
        // Never while a restore or recovery may change the wallet.
        guard !isChangingWallet else { throw CreditsBusy() }
        // A request belongs to the wallet it is made for: know it first,
        // unless the call is shared or the book already paid for.
        if wallet == nil, runningUnlock(placed, credit) == nil, paidRecord(placed, credit) == nil {
            _ = try await currentWallet()
            guard !isChangingWallet else { throw CreditsBusy() }
        }

        // Everything up to starting the task runs without suspending, so two
        // calls can never both decide to send a new request.
        if let shared = runningUnlock(placed, credit) { return try await shared.value }
        // Already paid for (the caller normally checks entitlement first).
        if let paid = paidRecord(placed, credit) { return paid }
        guard let walletID = wallet?.walletID else { throw CreditsBusy() }
        let pending = try pendingRequest(for: placed, credit: credit, walletID: walletID, saving: saving)
        if let shared = inFlight[pending.requestID] {
            return try await shared.task.value
        }
        let task = Task { try await self.send(pending, placed: placed, saving: saving, mayReplaceConflict: true) }
        inFlight[pending.requestID] = (pending, task)
        isUnlocking = true
        defer {
            inFlight[pending.requestID] = nil
            isUnlocking = !inFlight.isEmpty
        }
        return try await task.value
    }

    /// Buys a pack. Returns the checkout page's URL when payment happens in
    /// the browser; `DirectStorefront` has already opened it. Only `.paid`
    /// sets `paymentPending`: opening the checkout page or waiting for Ask to
    /// Buy is not a payment.
    public func buy(_ pack: BookPack) async throws -> URL? {
        guard !isBuying else { return nil }
        guard !isChangingWallet else { throw CreditsBusy() }
        isBuying = true
        defer { isBuying = false }
        let atStart = account
        // Exactly one purchase: no renewal and retry here, since a second
        // storefront call could charge twice.
        let wallet = try await currentWallet()
        let sent = startRequest(wallet)
        let result = try await storefront.buy(pack, wallet: wallet)
        switch result {
        case .credited(let account, let id):
            if let id { paymentCounted(id) }
            // A reply dropped only for its order is read again, so the call
            // ends with the paid balance. If that read fails the purchase
            // still succeeded: show it as on its way until a reply that
            // includes it, or without a transaction, until the balance shows it.
            if apply(account, from: sent) == .outOfOrder {
                let answered = lastSerial
                if !(await readAccountAgain()) {
                    if id == nil { markPaid(since: atStart) } else { countedUnread(after: answered) }
                }
            }
            return nil
        case .paid(let id?):
            paymentAwaited(id)
            return nil
        case .paidBeingSent(let id):
            paymentBeingSent(id)
            return nil
        case .paid(nil):
            markPaid(since: atStart)
            return nil
        case .refused(let error, let id):
            paymentRefused(id, error)
            return nil
        case .openURL(let url):
            // Compared with when the link `photobooks://purchased` arrives.
            openedCheckout = OpenedCheckout(account: account)
            return url
        case .pending, .cancelled:
            return nil
        }
    }

    private func runningUnlock(_ placed: [PhotoFingerprint], _ credit: Int) -> Task<UnlockRecord, Error>? {
        inFlight.values.first {
            $0.pending.number == credit && BookUnlockRule.isSameBook(placed: placed, baseline: $0.pending.baseline)
        }?.task
    }

    private func paidRecord(_ placed: [PhotoFingerprint], _ credit: Int) -> UnlockRecord? {
        Self.covering(placed, archivedRecords).first { $0.receipt.credit == credit }?.record
    }

    /// The packs on sale and their prices, from the App Store or the server.
    public func offers() async throws -> [PackOffer] {
        try await storefront.offers()
    }

    /// Sends a signed App Store transaction (a purchase, a refund or a
    /// lifetime pack) with the wallet, renewing it once on `unauthorized`
    /// like every other call. Returns once the server counted it: only then
    /// may the caller finish the transaction.
    /// - Parameter isPayment: false for a refund, which is never shown as
    ///   a payment on its way.
    @discardableResult
    public func submitAppStoreTransaction(_ signed: String, isPayment: Bool = true) async throws -> Account {
        let (reply, sent) = try await authorized { [api] wallet in
            try await api.submitAppleTransaction(signed, secret: wallet.secret)
        }
        if apply(reply, from: sent) == .outOfOrder {
            let answered = lastSerial
            if !(await readAccountAgain()), isPayment { countedUnread(after: answered) }
        }
        return reply
    }

    /// `photobooks://purchased`: refreshes. Any web page can open that link,
    /// so it shows the payment as on its way only when this app opened a
    /// checkout page since launch and the credits are not there yet,
    /// compared with the balance when that page opened. Returns whether the
    /// payment is still awaited.
    func purchasedLinkOpened() async -> Bool {
        await refresh()
        guard let opened = openedCheckout else { return false }
        openedCheckout = nil
        markPaid(since: opened.account)
        return balancePending
    }

    /// App Store build: fetches the Apple account's wallet again (with a new
    /// secret). The sideload build never replaces its wallet, since a new one
    /// would be empty; it reads the balance instead.
    public func restore() async throws {
        try await changingWallet { try await restoreAlone() }
    }

    private func restoreAlone() async throws {
        if storefront.kind == .appStore {
            _ = try await obtainWallet(restoring: true)
            // Payments the server refused earlier are sent again now.
            await storefront.submitUnfinished(to: self, retryingRefused: true)
            // A payment counted meanwhile shows at once.
            _ = await readAccountAgain()
        } else {
            // No wallet yet: nothing to restore, and no empty one is made.
            guard mayUseWallet() else { return }
            let (account, sent) = try await authorized { [api] wallet in try await api.account(secret: wallet.secret) }
            apply(account, from: sent)
        }
    }

    // MARK: - Linking and recovery

    /// How a recovery code was used.
    public enum RecoveryOutcome: Equatable, Sendable {
        /// This device uses the code's wallet now.
        case recovered
        /// The code belongs to another wallet and this device may lose a
        /// balance of its own. Nothing changed: pass it to
        /// `confirmRecovery(_:)` once the user agrees.
        case needsConfirmation(RecoveryConfirmation)
    }

    /// What this device may leave behind when a recovery code's wallet
    /// replaces its own.
    public enum OwnBalance: Equatable, Sendable {
        case books(Int)
        case lifetime
        /// Not known for sure: no balance read yet, a payment not counted,
        /// or an unlock not finished.
        case unknown
    }

    /// A recovery the user still has to agree to. It holds the wallet the
    /// server granted for the code, never shown in text.
    public struct RecoveryConfirmation: Equatable, Sendable, CustomStringConvertible,
                                        CustomDebugStringConvertible, CustomReflectable {
        public let ownBalance: OwnBalance
        fileprivate let grant: WalletGrant
        fileprivate let askedSecret: String?

        public var description: String { "RecoveryConfirmation(\(ownBalance))" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: ["ownBalance": ownBalance]) }
    }

    /// The user agreed: this device uses the wallet granted by the first
    /// call, without asking the server again. If this device's wallet or
    /// balance changed since the question, it asks again instead.
    public func confirmRecovery(_ confirmation: RecoveryConfirmation) throws -> RecoveryOutcome {
        try changingWallet {
            let now = ownBalance(replacedBy: confirmation.grant.walletID)
            guard now == confirmation.ownBalance, wallet?.secret == confirmation.askedSecret else {
                guard let now else { return try recovered(with: confirmation.grant) }
                return .needsConfirmation(RecoveryConfirmation(ownBalance: now, grant: confirmation.grant,
                                                               askedSecret: wallet?.secret))
            }
            return try recovered(with: confirmation.grant)
        }
    }

    /// Adopts a recovered wallet. Payment tracking of the wallet it
    /// replaces never applies to the new one; store transactions not yet
    /// delivered are still awaited and go to the new wallet.
    ///
    /// Another wallet (or none known here) also drops the saved unlock
    /// requests: finishing one with the new wallet would spend its credit,
    /// while the step promises it never uses a second one. Nothing is lost:
    /// back on the old wallet, the server returns its first receipt for the
    /// same photos.
    ///
    /// A wallet this build does not accept, or one the store cannot save,
    /// changes nothing: the saved requests and the payment tracking stay
    /// as they were.
    private func recovered(with grant: WalletGrant) throws -> RecoveryOutcome {
        guard verifier.accepted.contains(grant.environment) else {
            throw CreditsError.server("environment_mismatch")
        }
        guard wallet?.walletID != grant.walletID else {
            _ = try adopt(grant)
            return .recovered
        }
        let savedFiles = pendingFiles()
        let tracking = (balancePending, paymentBaseline, openedCheckout, countedUnreadAfter)
        do {
            try discardPendingRequests()
            balancePending = false
            paymentBaseline = nil
            openedCheckout = nil
            countedUnreadAfter = nil
            _ = try adopt(grant)
        } catch {
            restorePendingFiles(savedFiles)
            (balancePending, paymentBaseline, openedCheckout, countedUnreadAfter) = tracking
            updatePaymentState()
            throw error
        }
        updatePaymentState()
        return .recovered
    }

    /// Sideload build: uses the wallet of a recovery code on this device,
    /// with a new secret. A wrong code throws and changes nothing. When the
    /// code belongs to another wallet and this device may have a balance of
    /// its own, nothing changes until `confirmRecovery(_:)`.
    public func recover(code: String) async throws -> RecoveryOutcome {
        try await changingWallet {
            let grant = try await api.recoverWallet(code: code)
            // Never asks about a wallet this build cannot use.
            guard verifier.accepted.contains(grant.environment) else {
                throw CreditsError.server("environment_mismatch")
            }
            if let own = ownBalance(replacedBy: grant.walletID) {
                return .needsConfirmation(RecoveryConfirmation(ownBalance: own, grant: grant, askedSecret: wallet?.secret))
            }
            return try recovered(with: grant)
        }
    }

    /// Asks the server to email a new recovery code. It answers the same
    /// whether or not it knows the address.
    public func resendRecoveryCode(email: String) async throws {
        try await api.resendRecoveryCode(email: email)
    }

    /// What this device may leave behind when another wallet replaces
    /// it; nil when nothing would be (no wallet here, the same wallet, or
    /// an empty balance with nothing on its way). Receipts of paid books
    /// stay in the archive either way.
    private func ownBalance(replacedBy walletID: String) -> OwnBalance? {
        let current: Wallet?
        do {
            current = try wallet ?? Self.storedWallet(in: wallets, accepted: verifier.accepted)
        } catch {
            // The store cannot be read: it may hold a paid wallet.
            return .unknown
        }
        guard let current, current.walletID != walletID else { return nil }
        let unsure = account == nil || balancePending || openedCheckout != nil || countedUnreadAfter != nil
            || !awaitedPayments.isEmpty || !refusedPayments.isEmpty
            || pendingRequests.contains { $0.walletID == current.walletID } || !inFlight.isEmpty
        if unsure { return .unknown }
        guard let account else { return .unknown }
        if account.unlimited != nil { return .lifetime }
        return account.booksLeft > 0 ? .books(account.booksLeft) : nil
    }

    // MARK: - One wallet call at a time

    /// Runs a call that can change this device's wallet: alone, never
    /// together with another one, a purchase or an unlock. The check and
    /// the claim happen before the first suspension.
    private func changingWallet<T>(_ call: () async throws -> T) async throws -> T {
        try claimWalletChange()
        defer { isChangingWallet = false }
        return try await call()
    }

    private func changingWallet<T>(_ call: () throws -> T) throws -> T {
        try claimWalletChange()
        defer { isChangingWallet = false }
        return try call()
    }

    private func claimWalletChange() throws {
        guard mayChangeWallet else { throw CreditsBusy() }
        isChangingWallet = true
    }

    /// A payment without a transaction ID (the website's): pending unless
    /// the credits already arrived after `start`.
    private func markPaid(since start: Account?) {
        if let account, Self.showsPayment(account, since: start) { return }
        balancePending = true
        paymentBaseline = start
        updatePaymentState()
    }

    /// A store payment was made but not counted yet (also one that could not
    /// be sent for a temporary reason), so nobody buys again while offline.
    func paymentAwaited(_ id: UInt64) {
        guard !countedPayments.contains(id) else { return }
        refusedPayments.removeAll { $0.id == id }
        awaitedPayments.insert(id)
        updatePaymentState()
    }

    /// Paid, and the listener is sending it: awaited unless its outcome is
    /// already known.
    func paymentBeingSent(_ id: UInt64) {
        guard !countedPayments.contains(id), !refusedPayments.contains(where: { $0.id == id }) else { return }
        awaitedPayments.insert(id)
        updatePaymentState()
    }

    /// The server definitely refused a store purchase.
    func paymentRefused(_ id: UInt64, _ error: CreditsError) {
        guard !countedPayments.contains(id) else { return }
        awaitedPayments.remove(id)
        refusedPayments.removeAll { $0.id == id }
        refusedPayments.append((id, error))
        updatePaymentState()
    }

    /// The server counted the transaction.
    func paymentCounted(_ id: UInt64) {
        countedPayments.insert(id)
        paymentForgotten(id)
    }

    /// Not a payment to show (a refund): leaves both lists.
    func paymentForgotten(_ id: UInt64) {
        awaitedPayments.remove(id)
        refusedPayments.removeAll { $0.id == id }
        updatePaymentState()
    }

    /// A counted payment the balance shown may not include: pending until a
    /// reply to a request sent after `serial` is applied. Never compares
    /// balances, since a credit spent elsewhere would keep it on for good.
    private func countedUnread(after serial: Int) {
        // A newer reply arrived while reading again: it includes the payment.
        guard lastAppliedSerial <= serial else { return }
        countedUnreadAfter = max(countedUnreadAfter ?? serial, serial)
        updatePaymentState()
    }

    private func updatePaymentState() {
        let pending = balancePending || !awaitedPayments.isEmpty || countedUnreadAfter != nil
        if paymentPending != pending { paymentPending = pending }
        let problem = refusedPayments.last?.error
        if paymentProblem != problem { paymentProblem = problem }
    }

    private static func showsPayment(_ account: Account, since start: Account?) -> Bool {
        account.unlimited != nil && start?.unlimited == nil || account.booksLeft > (start?.booksLeft ?? 0)
    }

    /// False only for the sideload build when the store definitely holds no
    /// wallet. A store that cannot be read counts as true, so the call fails
    /// as before instead of looking like a fresh install.
    private func mayUseWallet() -> Bool {
        guard storefront.kind == .direct, wallet == nil else { return true }
        do {
            return try Self.storedWallet(in: wallets, accepted: verifier.accepted) != nil
        } catch {
            return true
        }
    }

    /// A new `GET /account`, applied. False when it failed.
    private func readAccountAgain() async -> Bool {
        guard let reply = try? await authorized({ [api] wallet in
            try await api.account(secret: wallet.secret)
        }) else { return false }
        apply(reply.0, from: reply.1)
        return true
    }

    // MARK: - Wallet

    /// Runs `call` with the wallet, creating the first one if needed. On
    /// `unauthorized`, the App Store build obtains its wallet again once and
    /// retries once. The sideload build surfaces the error: a new wallet would
    /// be an empty one.
    private func authorized<T: Sendable>(_ call: @Sendable (Wallet) async throws -> T) async throws -> (T, Sent) {
        let first = try await currentWallet()
        do {
            let sent = startRequest(first)
            return (try await call(first), sent)
        } catch CreditsError.server("unauthorized") where storefront.kind == .appStore {
            // Another call may already have replaced the wallet.
            let renewed: Wallet
            if let current = wallet, current.secret != first.secret {
                renewed = current
            } else {
                renewed = try await obtainWallet()
            }
            let sent = startRequest(renewed)
            return (try await call(renewed), sent)
        }
    }

    private func startRequest(_ wallet: Wallet) -> Sent {
        lastSerial += 1
        return Sent(secret: wallet.secret, serial: lastSerial)
    }

    /// The stored wallet, or a new one only when the store definitely has
    /// none: a Keychain that cannot be read must never lead to a new wallet
    /// replacing a paid one.
    private func currentWallet() async throws -> Wallet {
        if let wallet { return wallet }
        if let stored = try Self.storedWallet(in: wallets, accepted: verifier.accepted) {
            wallet = stored
            return stored
        }
        return try await obtainWallet()
    }

    private static func storedWallet(in wallets: any WalletStoring,
                                     accepted: Set<CreditsEnvironment>) throws -> Wallet? {
        for environment in [CreditsEnvironment.production, .sandbox] where accepted.contains(environment) {
            if let wallet = try wallets.wallet(in: environment) { return wallet }
        }
        return nil
    }

    /// One storefront request at a time, shared by every caller.
    /// `restoring`: the user asked, so the storefront may ask for a password.
    private func obtainWallet(restoring: Bool = false) async throws -> Wallet {
        if let walletTask { return try await walletTask.value }
        let task = Task { () throws -> Wallet in
            let grant = try await restoring ? self.storefront.restoreWallet() : self.storefront.obtainWallet()
            return try self.adopt(grant)
        }
        walletTask = task
        defer { walletTask = nil }
        return try await task.value
    }

    private func adopt(_ grant: WalletGrant) throws -> Wallet {
        guard verifier.accepted.contains(grant.environment) else {
            throw CreditsError.server("environment_mismatch")
        }
        let adopted = Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment,
                             pass: grant.account.pass)
        try wallets.save(adopted)
        wallet = adopted
        // Newer than anything sent with the previous wallet.
        apply(grant.account, from: startRequest(adopted))
        return adopted
    }

    /// Applies a reply unless it was requested with another wallet's secret
    /// (the wallet was replaced meanwhile) or a newer reply was applied
    /// already. Returns whether it was applied.
    @discardableResult
    private func apply(_ new: Account, from sent: Sent) -> ApplyOutcome {
        guard wallet?.secret == sent.secret else { return .otherWallet }
        guard sent.serial > lastAppliedSerial else { return .outOfOrder }
        lastAppliedSerial = sent.serial
        if var stored = wallet, stored.environment == new.environment {
            // The server decides which wallet a secret belongs to: its ID may
            // change while the secret stays the same.
            let before = stored
            stored.walletID = new.walletID
            stored.pass = new.pass
            if stored != before {
                try? wallets.save(stored)
                wallet = stored
            }
            if stored.walletID != before.walletID {
                followWallet(from: before.walletID, to: stored.walletID)
            }
        }
        if balancePending, Self.showsPayment(new, since: paymentBaseline ?? account) {
            balancePending = false
            paymentBaseline = nil
            updatePaymentState()
        }
        if let after = countedUnreadAfter, sent.serial > after {
            countedUnreadAfter = nil
            updatePaymentState()
        }
        account = new
        updatedAt = now()
        isUnreachable = false
        refreshError = nil
        writeCache()
        return .applied
    }

    // MARK: - Unlock requests

    private struct PendingUnlock: Codable {
        var requestID: String
        var baseline: [PhotoFingerprint]
        /// The wallet it was made for, the only one it is ever sent with.
        var walletID: String
        /// Nil in requests saved by older versions: credit 1.
        var credit: Int?
        var number: Int { credit ?? 1 }
    }

    /// Saved requests of this device's wallet. Another wallet's (another
    /// build's, or one used before) are never offered or sent.
    private var ownPendingRequests: [PendingUnlock] {
        guard let walletID = wallet?.walletID else { return [] }
        return pendingRequests.filter { $0.walletID == walletID }
    }

    /// The server moved this wallet to another ID with the same secret: its saved requests follow, on disk too.
    private func followWallet(from old: String, to new: String) {
        for index in pendingRequests.indices where pendingRequests[index].walletID == old {
            pendingRequests[index].walletID = new
            let pending = pendingRequests[index]
            try? JSONEncoder().encode(pending).write(to: pendingURL(pending.requestID), options: .atomic)
        }
    }

    private var pendingDirectory: URL { directory.appendingPathComponent("pending-unlocks", isDirectory: true) }

    private func pendingURL(_ requestID: String) -> URL {
        pendingDirectory.appendingPathComponent("\(requestID).json")
    }

    /// A saved request for the same book, or a new one, written to disk
    /// when `saving`. A saved one is reused even when photos changed since,
    /// so a lost reply never costs a second credit. Throws if a new one
    /// cannot be saved.
    private func pendingRequest(for placed: [PhotoFingerprint], credit: Int, walletID: String,
                                saving: Bool) throws -> PendingUnlock {
        let saved = pendingRequests.filter {
            $0.walletID == walletID && $0.number == credit && BookUnlockRule.isSameBook(placed: placed, baseline: $0.baseline)
        }
        if let best = saved.min(by: {
            BookUnlockRule.newPhotoCount(placed: placed, baseline: $0.baseline)
                < BookUnlockRule.newPhotoCount(placed: placed, baseline: $1.baseline)
        }) {
            return best
        }
        return try newPendingRequest(for: placed, credit: credit, walletID: walletID, saving: saving)
    }

    /// A new request, written to disk before it is used when `saving`.
    private func newPendingRequest(for placed: [PhotoFingerprint], credit: Int, walletID: String,
                                   saving: Bool) throws -> PendingUnlock {
        let pending = PendingUnlock(requestID: UUID().uuidString.lowercased(), baseline: placed, walletID: walletID,
                                    credit: credit)
        guard saving else { return pending }
        try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: pendingURL(pending.requestID), options: .atomic)
        pendingRequests.append(pending)
        return pending
    }

    private static func loadPendingRequests(in directory: URL) -> [PendingUnlock] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? JSONDecoder().decode(PendingUnlock.self, from: Data(contentsOf: $0)) }
            .filter { !$0.baseline.isEmpty }
    }

    /// Deletes every saved unlock request, on disk and here. Throws when a
    /// file stays: the caller must then not switch wallets, or the request
    /// would load again after a relaunch and be finished with the new one.
    private func discardPendingRequests() throws {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)) ?? []
        var firstError: Error?
        for file in files where file.pathExtension == "json" {
            do {
                try manager.removeItem(at: file)
            } catch {
                if manager.fileExists(atPath: file.path) { firstError = firstError ?? error }
            }
        }
        // What is left on disk is what a relaunch would load.
        pendingRequests = Self.loadPendingRequests(in: pendingDirectory)
        if let firstError { throw firstError }
    }

    /// The saved request files as they are on disk now.
    private func pendingFiles() -> [(url: URL, data: Data)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url in
            (try? Data(contentsOf: url)).map { (url, $0) }
        }
    }

    /// Writes back the files `pendingFiles()` read that are gone, and loads
    /// them again.
    private func restorePendingFiles(_ files: [(url: URL, data: Data)]) {
        try? FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        for file in files where !FileManager.default.fileExists(atPath: file.url.path) {
            try? file.data.write(to: file.url, options: .atomic)
        }
        pendingRequests = Self.loadPendingRequests(in: pendingDirectory)
    }

    private func removePending(_ pending: PendingUnlock) {
        try? FileManager.default.removeItem(at: pendingURL(pending.requestID))
        pendingRequests.removeAll { $0.requestID == pending.requestID }
    }

    /// - Parameter mayReplaceConflict: on `request_conflict` (another wallet
    ///   already used this request ID), drop the request and send once more
    ///   with a new ID and the current photos. At most once per `unlock()`.
    private func send(_ pending: PendingUnlock, placed: [PhotoFingerprint], saving: Bool,
                      mayReplaceConflict: Bool) async throws -> UnlockRecord {
        let digest = BookUnlockRule.digest(of: pending.baseline, credit: pending.number)
        let reply: UnlockReply
        let sent: Sent
        do {
            // Only the unlock call's own answer can drop the request. Failing
            // to get the wallet again says nothing about an earlier attempt.
            (reply, sent) = try await authorized { [api] wallet in
                // Never with another wallet: it would spend a second credit.
                guard wallet.walletID == pending.walletID else { throw CreditsBusy() }
                do {
                    return try await api.unlock(requestID: pending.requestID, digest: digest,
                                                beyondLifetime: pending.number > 1, secret: wallet.secret)
                } catch CreditsError.server(let code) where Self.definiteRefusals.contains(code) {
                    throw UnlockRefused(code: code)
                }
            }
        } catch let refused as UnlockRefused {
            removePending(pending)
            if refused.code == "request_conflict", mayReplaceConflict {
                return try await send(try newPendingRequest(for: placed, credit: pending.number, walletID: pending.walletID,
                                                            saving: saving),
                                      placed: placed, saving: saving, mayReplaceConflict: false)
            }
            throw CreditsError.server(refused.code)
        }
        if apply(reply.account, from: sent) == .outOfOrder {
            // A refresh handled by the server earlier was applied first:
            // read again so the balance includes this unlock. A failed read
            // never turns the paid unlock into an error.
            _ = await readAccountAgain()
        }
        let record = UnlockRecord(receipt: reply.receipt, baseline: pending.baseline)
        receiptVerifications += 1
        guard let receipt = verifier.receipt(of: record), receipt.credit == pending.number else {
            throw UnlockError.invalidReceipt
        }
        do {
            try archive.add(record)
            archivedRecords.append(VerifiedRecord(record: record, receipt: receipt))
            removePending(pending)
        } catch {
            // Keep the request: sending it again returns the same receipt for free.
        }
        return record
    }

    // MARK: - Cache

    private struct CachedAccount: Codable {
        var account: Account
        var updatedAt: Date
    }

    private var cacheURL: URL { directory.appendingPathComponent("account.json") }

    /// The last account without its pass: the pass lives only in the Keychain.
    private func writeCache() {
        guard var cached = account, let updatedAt else { return }
        cached.pass = nil
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? CreditsJSON.encoder.encode(CachedAccount(account: cached, updatedAt: updatedAt))
            .write(to: cacheURL, options: .atomic)
    }
}

/// Another call that changes this device's wallet, a purchase or an unlock
/// runs: nothing was sent. Not a success and not a failure to show.
public struct CreditsBusy: Error, Equatable, Sendable {
    public init() {}
}

/// The unlock call itself definitely refused the request.
private struct UnlockRefused: Error {
    let code: String
}
