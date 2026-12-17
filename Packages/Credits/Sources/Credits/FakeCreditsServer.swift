#if DEBUG
import CryptoKit
import Foundation

/// An in-memory credits server for tests, UI tests and debug launch
/// arguments. Debug builds only. It follows the contract's rules: the same
/// request ID or the same digest from one wallet returns the first receipt for
/// free, and it signs with the public test key, never the production key.
public actor FakeCreditsServer: CreditsAPI {
    public enum Call: Hashable, Sendable {
        case createWallet, appleWallet, recoverWallet, resendRecoveryCode, account, submitAppleTransaction
        case offers, checkout, unlock, createLinkCode, link
    }

    /// `before`: the call fails and changes nothing. `after`: the call is
    /// applied but the reply is lost.
    public enum Failure: Sendable {
        case before(CreditsError)
        case after(CreditsError)
    }

    /// The test key pair shared with the server's tests
    /// (`photobooks-unlock-vector.json`). Public, never the production key.
    public static let testPublicKey = SignedToken.data(base64URL: "HntplG-iIuET-Muj_zXCAFnMFLG--Y7NJzQclmga-ps")!
    public static let testPrivateKey = Data(base64Encoded: "MC4CAQAwBQYDK2VwBCIEIPfgEtZWWI+nJDtSnPlOTWWW7fuUrfKEG/mMYfOfqOsI")!.suffix(32)

    private struct WalletState {
        var environment: CreditsEnvironment
        var booksLeft = 0
        var unlimited: Account.Unlimited?
        var history: [Account.HistoryEntry] = []
    }

    private struct Unlock {
        var walletID: String
        var digest: String
        var receipt: String
    }

    private let environment: CreditsEnvironment
    private let signingKey: Data
    private let now: @Sendable () -> Date

    private var wallets: [String: WalletState] = [:]
    private var secrets: [String: String] = [:]
    private var mergedInto: [String: String] = [:]
    private var appleWallets: [String: String] = [:]
    private var recoveryCodes: [String: String] = [:]
    private var linkCodes: [String: (walletID: String, expiresAt: Date)] = [:]
    private var unlocksByRequest: [String: Unlock] = [:]
    private var transactions: Set<String> = []
    private var failures: [Call: [Failure]] = [:]
    private var paused: Set<Call> = []
    private var waiting: [Call: [Waiter]] = [:]
    private var heldReplies: Set<Call> = []
    private var waitingReplies: [Call: [Waiter]] = [:]
    private var lastWaiter = 0

    /// A paused call or held reply; resumed with true when released.
    private struct Waiter {
        let id: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    /// How long a paused call or a held reply waits at most. A test whose
    /// rule is broken then fails with `HeldTooLong` instead of hanging.
    public var holdLimit: Duration = .seconds(30)

    /// A paused call or held reply was never released within `holdLimit`.
    public struct HeldTooLong: Error, Equatable, Sendable {
        public let call: Call
    }
    private var offline = false

    /// Every call received, in order, including failed ones.
    public private(set) var requests: [Call] = []
    /// The secret of the last wallet granted, for tests that check it never
    /// shows up in text.
    public private(set) var lastGrantSecret: String?
    /// The `requestID` of every unlock call received.
    public private(set) var unlockRequestIDs: [String] = []

    public init(environment: CreditsEnvironment = .production, signingKey: Data = FakeCreditsServer.testPrivateKey,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.environment = environment
        self.signingKey = signingKey
        self.now = now
    }

    // MARK: - Control

    /// The next call of this kind fails. Several queue up in order.
    public func fail(_ call: Call, _ failure: Failure) {
        failures[call, default: []].append(failure)
    }

    /// Every call fails with `unreachable` before it is applied.
    public func setOffline(_ offline: Bool) {
        self.offline = offline
    }

    /// Calls of this kind wait (after being counted) until `resume`.
    public func pause(_ call: Call) {
        paused.insert(call)
    }

    public func resume(_ call: Call) {
        paused.remove(call)
        waiting.removeValue(forKey: call)?.forEach { $0.continuation.resume(returning: true) }
    }

    /// Calls of this kind are applied, then their reply waits until
    /// `releaseReply`: a slow answer that reports the state at apply time.
    public func holdReply(_ call: Call) {
        heldReplies.insert(call)
    }

    public func releaseReply(_ call: Call) {
        heldReplies.remove(call)
        waitingReplies.removeValue(forKey: call)?.forEach { $0.continuation.resume(returning: true) }
    }

    public func count(_ call: Call) -> Int {
        requests.filter { $0 == call }.count
    }

    public func booksLeft(walletID: String) -> Int? {
        wallets[resolve(walletID)]?.booksLeft
    }

    /// Adds a paid pack to the wallet, as a completed checkout would.
    public func credit(_ pack: BookPack, walletID: String) {
        let id = resolve(walletID)
        guard var state = wallets[id] else { return }
        let credits = Self.credits(pack)
        if pack == .lifetime { state.unlimited = .lifetime } else { state.booksLeft += credits }
        state.history.append(.init(at: now(), type: .bought, pack: pack, credits: credits))
        wallets[id] = state
    }

    public func setUnlimited(_ unlimited: Account.Unlimited?, walletID: String) {
        wallets[resolve(walletID)]?.unlimited = unlimited
    }

    /// Every secret of the wallet stops working.
    public func revokeSecrets(walletID: String) {
        let id = resolve(walletID)
        secrets = secrets.filter { $0.value != id }
    }

    public func recoveryCode(walletID: String) -> String {
        let code = UUID().uuidString
        recoveryCodes[code] = resolve(walletID)
        return code
    }

    // MARK: - CreditsAPI

    public func createWallet() async throws -> WalletGrant {
        let started = try await begin(.createWallet)
        let id = UUID().uuidString.lowercased()
        wallets[id] = WalletState(environment: environment)
        return try await end(started, grant(id))
    }

    /// One wallet per Apple account, like the real server. A signed app
    /// transaction is read (never verified) for its `appTransactionId`, any
    /// other string is the account itself. The wallet ID is derived from it,
    /// so a relaunched app with a new, empty fake finds the same wallet that
    /// its earlier purchases name in their `appAccountToken`.
    public func appleWallet(appTransaction: String) async throws -> WalletGrant {
        let started = try await begin(.appleWallet)
        let appleAccount = (Self.signedPayload(appTransaction)?["appTransactionId"] as? String)
            .map { "appTransactionId:\($0)" } ?? appTransaction
        let id = appleWallets[appleAccount] ?? Self.walletID(appleAccount: appleAccount)
        appleWallets[appleAccount] = id
        if wallets[id] == nil { wallets[id] = WalletState(environment: environment) }
        return try await end(started, grant(resolve(id)))
    }

    public func recoverWallet(code: String) async throws -> WalletGrant {
        let started = try await begin(.recoverWallet)
        guard let id = recoveryCodes[code] else { throw CreditsError.server("invalid_code") }
        return try await end(started, grant(resolve(id)))
    }

    public func resendRecoveryCode(email: String) async throws {
        let started = try await begin(.resendRecoveryCode)
        try await end(started, ())
    }

    public func account(secret: String) async throws -> Account {
        let started = try await begin(.account)
        let id = try authenticate(secret)
        return try await end(started, account(id))
    }

    /// `transaction` is StoreKit's signed transaction, read but never
    /// verified, or `<pack>:<unique id>` in the package's tests. Each one
    /// counts once (per `originalTransactionId` when signed). Like the real
    /// server, it credits the wallet named in `appAccountToken`, else the
    /// caller's. A token naming a wallet this fake does not know is refused:
    /// the real server would credit that wallet from an earlier launch, never
    /// the caller's.
    public func submitAppleTransaction(_ transaction: String, secret: String) async throws -> Account {
        let started = try await begin(.submitAppleTransaction)
        let id = try authenticate(secret)
        guard let purchase = Self.applePurchase(transaction) else { throw CreditsError.server("not_verified") }
        var wallet = id
        if let named = purchase.walletID {
            guard wallets[resolve(named)] != nil else { throw CreditsError.server("not_verified") }
            wallet = resolve(named)
        }
        if transactions.insert(purchase.key).inserted { credit(purchase.pack, walletID: wallet) }
        return try await end(started, account(id))
    }

    public func offers() async throws -> [ServerOffer] {
        let started = try await begin(.offers)
        return try await end(started, [
            ServerOffer(pack: .books1, eur: 499, usd: 499), ServerOffer(pack: .books3, eur: 999, usd: 999),
            ServerOffer(pack: .books10, eur: 2499, usd: 2499), ServerOffer(pack: .lifetime, eur: 9999, usd: 9999)
        ])
    }

    public func checkout(pack: BookPack, currency: String, secret: String) async throws -> URL {
        let started = try await begin(.checkout)
        let id = try authenticate(secret)
        guard wallets[id]?.unlimited == nil else { throw CreditsError.server("already_unlimited") }
        return try await end(started, URL(string: "https://checkout.invalid/\(pack.rawValue)?currency=\(currency)")!)
    }

    public func unlock(requestID: String, digest: String, secret: String) async throws -> UnlockReply {
        unlockRequestIDs.append(requestID)
        let started = try await begin(.unlock)
        let id = try authenticate(secret)
        guard digest.count == 43, SignedToken.data(base64URL: digest) != nil else {
            throw CreditsError.server("bad_request")
        }
        if let prior = unlocksByRequest[requestID] {
            guard prior.digest == digest, resolve(prior.walletID) == id else {
                throw CreditsError.server("request_conflict")
            }
            return try await end(started, UnlockReply(receipt: prior.receipt, account: account(id)))
        }
        if let prior = unlocksByRequest.values.first(where: { resolve($0.walletID) == id && $0.digest == digest }) {
            unlocksByRequest[requestID] = prior
            return try await end(started, UnlockReply(receipt: prior.receipt, account: account(id)))
        }
        guard var state = wallets[id] else { throw CreditsError.server("unauthorized") }
        let cost = state.unlimited == nil ? 1 : 0
        guard state.booksLeft >= cost else { throw CreditsError.server("no_credits") }
        state.booksLeft -= cost
        state.history.append(.init(at: now(), type: .used, pack: nil, credits: cost))
        wallets[id] = state
        let receipt = try sign(#"{"v":1,"digest":"\#(digest)","env":"\#(state.environment.rawValue)","iat":\#(Int(now().timeIntervalSince1970))}"#,
                               context: "photobooks-unlock-v1:")
        unlocksByRequest[requestID] = Unlock(walletID: id, digest: digest, receipt: receipt)
        return try await end(started, UnlockReply(receipt: receipt, account: account(id)))
    }

    public func createLinkCode(secret: String) async throws -> LinkCode {
        let started = try await begin(.createLinkCode)
        let id = try authenticate(secret)
        linkCodes = linkCodes.filter { $0.value.walletID != id }
        let code = String(UUID().uuidString.prefix(11))
        let expiresAt = now().addingTimeInterval(600)
        linkCodes[code] = (id, expiresAt)
        return try await end(started, LinkCode(code: code, expiresAt: expiresAt))
    }

    /// Merges the caller's wallet into the one that made the code.
    public func link(code: String, secret: String) async throws -> Account {
        let started = try await begin(.link)
        let from = try authenticate(secret)
        guard let entry = linkCodes.removeValue(forKey: code), entry.expiresAt > now(),
              case let into = resolve(entry.walletID), into != from,
              let source = wallets[from], var target = wallets[into]
        else { throw CreditsError.server("invalid_code") }
        target.booksLeft += source.booksLeft
        target.unlimited = target.unlimited ?? source.unlimited
        target.history = (target.history + source.history).sorted { $0.at < $1.at }
        wallets[into] = target
        wallets[from] = nil
        mergedInto[from] = into
        for (key, value) in secrets where value == from { secrets[key] = into }
        return try await end(started, account(into))
    }

    // MARK: - Helpers

    /// A call in progress and the fault queued for after it is applied.
    private struct Started {
        let call: Call
        let failure: Failure?
    }

    private func begin(_ call: Call) async throws -> Started {
        requests.append(call)
        if paused.contains(call) { try await wait(call, reply: false) }
        if offline { throw CreditsError.unreachable }
        guard var queued = failures[call], !queued.isEmpty else { return Started(call: call, failure: nil) }
        let failure = queued.removeFirst()
        failures[call] = queued
        if case .before(let error) = failure { throw error }
        return Started(call: call, failure: failure)
    }

    private func end<T: Sendable>(_ started: Started, _ value: T) async throws -> T {
        if heldReplies.contains(started.call) { try await wait(started.call, reply: true) }
        if case .after(let error) = started.failure { throw error }
        return value
    }

    /// Waits until released, or throws `HeldTooLong` after `holdLimit`.
    private func wait(_ call: Call, reply: Bool) async throws {
        lastWaiter += 1
        let id = lastWaiter
        let limit = holdLimit
        let released = await withCheckedContinuation { continuation in
            let waiter = Waiter(id: id, continuation: continuation)
            if reply { waitingReplies[call, default: []].append(waiter) } else { waiting[call, default: []].append(waiter) }
            Task {
                try? await Task.sleep(for: limit)
                await self.giveUp(id)
            }
        }
        if !released { throw HeldTooLong(call: call) }
    }

    private func giveUp(_ id: Int) {
        for call in waiting.keys {
            if let index = waiting[call]?.firstIndex(where: { $0.id == id }) {
                waiting[call]?.remove(at: index).continuation.resume(returning: false)
                return
            }
        }
        for call in waitingReplies.keys {
            if let index = waitingReplies[call]?.firstIndex(where: { $0.id == id }) {
                waitingReplies[call]?.remove(at: index).continuation.resume(returning: false)
                return
            }
        }
    }

    /// The payload of a signed StoreKit form (`header.payload.signature`),
    /// unverified; nil for anything else.
    static func signedPayload(_ jws: String) -> [String: Any]? {
        let parts = jws.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let data = SignedToken.data(base64URL: String(parts[1])) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The pack, the key it counts once under, and the wallet it names.
    static func applePurchase(_ transaction: String) -> (pack: BookPack, key: String, walletID: String?)? {
        if let payload = signedPayload(transaction) {
            guard let pack = (payload["productId"] as? String).flatMap(BookPack.init(appStoreProductID:)),
                  let original = payload["originalTransactionId"] as? String, !original.isEmpty
            else { return nil }
            return (pack, "apple:\(original)", (payload["appAccountToken"] as? String)?.lowercased())
        }
        guard let pack = transaction.split(separator: ":").first.flatMap({ BookPack(rawValue: String($0)) }) else {
            return nil
        }
        return (pack, transaction, nil)
    }

    /// A UUID derived from the Apple account, the same on every launch.
    static func walletID(appleAccount: String) -> String {
        var bytes = Array(SHA256.hash(data: Data("fake-apple-wallet:\(appleAccount)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString.lowercased()
    }

    private func resolve(_ walletID: String) -> String {
        mergedInto[walletID] ?? walletID
    }

    private func authenticate(_ secret: String) throws -> String {
        guard let id = secrets[secret] else { throw CreditsError.server("unauthorized") }
        return resolve(id)
    }

    private func grant(_ walletID: String) throws -> WalletGrant {
        let secret = UUID().uuidString + UUID().uuidString
        secrets[secret] = walletID
        lastGrantSecret = secret
        let account = try account(walletID)
        return WalletGrant(walletID: walletID, secret: secret, environment: account.environment, account: account)
    }

    private func account(_ walletID: String) throws -> Account {
        guard let state = wallets[walletID] else { throw CreditsError.server("unauthorized") }
        var pass: String?
        if state.unlimited != nil {
            let exp = Int(now().addingTimeInterval(30 * 24 * 3600).timeIntervalSince1970)
            pass = try sign(#"{"v":1,"wallet":"\#(walletID)","env":"\#(state.environment.rawValue)","exp":\#(exp)}"#,
                            context: "photobooks-lifetime-v1:")
        }
        return Account(walletID: walletID, environment: state.environment, booksLeft: state.booksLeft,
                       unlimited: state.unlimited, pass: pass, history: state.history)
    }

    private func sign(_ payloadJSON: String, context: String) throws -> String {
        let payload = Self.base64URL(Data(payloadJSON.utf8))
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: signingKey)
        let signature = try key.signature(for: Data((context + payload).utf8))
        return "v1.\(payload).\(Self.base64URL(signature))"
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func credits(_ pack: BookPack) -> Int {
        switch pack {
        case .books1: 1
        case .books3: 3
        case .books10: 10
        case .lifetime: 0
        }
    }
}

/// A storefront backed by `FakeCreditsServer`. App Store kind: one wallet per
/// fake Apple account, purchases are credited at once. Direct kind: a new
/// wallet each time, purchases open a checkout URL (credit them with
/// `FakeCreditsServer.credit`).
public struct FakeStorefront: Storefront {
    public let kind: StoreKind
    public let server: FakeCreditsServer
    public let appTransaction: String

    public init(server: FakeCreditsServer, kind: StoreKind, appTransaction: String = "fake-app-transaction") {
        self.server = server
        self.kind = kind
        self.appTransaction = appTransaction
    }

    public func offers() async throws -> [PackOffer] {
        try await server.offers().map { offer in
            let price = Decimal(offer.eur) / 100
            return PackOffer(pack: offer.pack, price: price, currencyCode: "EUR",
                             displayPrice: price.formatted(.currency(code: "EUR")))
        }
    }

    public func obtainWallet() async throws -> WalletGrant {
        switch kind {
        case .appStore: try await server.appleWallet(appTransaction: appTransaction)
        case .direct: try await server.createWallet()
        }
    }

    public func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        switch kind {
        case .appStore:
            .credited(try await server.submitAppleTransaction("\(pack.rawValue):\(UUID().uuidString)",
                                                              secret: wallet.secret),
                      transactionID: nil)
        case .direct:
            .openURL(try await server.checkout(pack: pack, currency: "EUR", secret: wallet.secret))
        }
    }
}
#endif
