import Foundation

/// What can be bought. The raw value is the server's `pack`.
public enum BookPack: String, CaseIterable, Codable, Sendable {
    case books1, books3, books10, lifetime
}

/// Which build talks to the server. The raw value is sent as `X-PhotoBooks-Store`.
public enum StoreKind: String, Codable, Sendable {
    case appStore = "appstore"
    case direct
}

/// A failed server call. `server` carries one of the contract's error codes;
/// everything else (no network, a timeout, a 5xx or reply without a code, an
/// unreadable reply) is `unreachable`.
public enum CreditsError: Error, Equatable, Sendable {
    case unreachable
    case server(String)

    /// Every error code in the contract.
    static let contractCodes: Set<String> = [
        "bad_request", "unauthorized", "no_credits", "environment_mismatch", "invalid_code",
        "request_conflict", "already_unlimited", "not_verified", "rate_limited", "not_configured"
    ]
}

/// A wallet's balance as the server reports it.
public struct Account: Codable, Equatable, Sendable {
    public enum Unlimited: String, Codable, Sendable {
        case lifetime, donor
    }

    public struct HistoryEntry: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case bought, used, refunded
        }

        public var at: Date
        public var type: Kind
        public var pack: BookPack?
        public var credits: Int

        public init(at: Date, type: Kind, pack: BookPack?, credits: Int) {
            self.at = at
            self.type = type
            self.pack = pack
            self.credits = credits
        }
    }

    public var walletID: String
    public var environment: CreditsEnvironment
    public var booksLeft: Int
    public var unlimited: Unlimited?
    /// Signed lifetime pass. Kept in the Keychain with the wallet, never in the cache file.
    public var pass: String?
    public var history: [HistoryEntry]

    public init(walletID: String, environment: CreditsEnvironment, booksLeft: Int, unlimited: Unlimited?,
                pass: String?, history: [HistoryEntry]) {
        self.walletID = walletID
        self.environment = environment
        self.booksLeft = booksLeft
        self.unlimited = unlimited
        self.pass = pass
        self.history = history
    }

    private enum CodingKeys: String, CodingKey {
        case walletID, environment, booksLeft, unlimited, pass, history
    }

    /// A history entry with a type or pack this app does not know is skipped,
    /// so a newer server never makes the whole account unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        walletID = try c.decode(String.self, forKey: .walletID)
        environment = try c.decode(CreditsEnvironment.self, forKey: .environment)
        booksLeft = try c.decode(Int.self, forKey: .booksLeft)
        unlimited = try c.decodeIfPresent(Unlimited.self, forKey: .unlimited)
        pass = try c.decodeIfPresent(String.self, forKey: .pass)
        history = try c.decode([Skippable<HistoryEntry>].self, forKey: .history).compactMap(\.value)
    }
}

/// Decodes to nil instead of failing.
private struct Skippable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// A wallet as the server hands it out: its ID, a device secret and the account.
public struct WalletGrant: Codable, Equatable, Sendable {
    public var walletID: String
    public var secret: String
    public var environment: CreditsEnvironment
    public var account: Account

    public init(walletID: String, secret: String, environment: CreditsEnvironment, account: Account) {
        self.walletID = walletID
        self.secret = secret
        self.environment = environment
        self.account = account
    }
}

/// `POST /unlocks` reply.
public struct UnlockReply: Codable, Equatable, Sendable {
    public var receipt: String
    public var account: Account

    public init(receipt: String, account: Account) {
        self.receipt = receipt
        self.account = account
    }
}

/// `POST /link-codes` reply.
public struct LinkCode: Codable, Equatable, Sendable {
    public var code: String
    public var expiresAt: Date

    public init(code: String, expiresAt: Date) {
        self.code = code
        self.expiresAt = expiresAt
    }
}

/// One entry of `GET /offers`: prices in cents, VAT included.
public struct ServerOffer: Codable, Equatable, Sendable {
    public var pack: BookPack
    public var eur: Int
    public var usd: Int

    public init(pack: BookPack, eur: Int, usd: Int) {
        self.pack = pack
        self.eur = eur
        self.usd = usd
    }
}

/// The credits server, one method per contract call (the two webhooks are
/// server-to-server and not here). Methods that take a `secret` send it as
/// `Authorization: Bearer`. Every method throws `CreditsError`.
public protocol CreditsAPI: Sendable {
    /// `POST /wallets`
    func createWallet() async throws -> WalletGrant
    /// `POST /wallets/apple`
    func appleWallet(appTransaction: String) async throws -> WalletGrant
    /// `POST /wallets/recover`
    func recoverWallet(code: String) async throws -> WalletGrant
    /// `POST /wallets/recover/resend`
    func resendRecoveryCode(email: String) async throws
    /// `GET /account`
    func account(secret: String) async throws -> Account
    /// `POST /apple/transactions`
    func submitAppleTransaction(_ transaction: String, secret: String) async throws -> Account
    /// `GET /offers`
    func offers() async throws -> [ServerOffer]
    /// `POST /checkout`
    func checkout(pack: BookPack, currency: String, secret: String) async throws -> URL
    /// `POST /unlocks`
    func unlock(requestID: String, digest: String, secret: String) async throws -> UnlockReply
    /// `POST /link-codes`
    func createLinkCode(secret: String) async throws -> LinkCode
    /// `POST /link`
    func link(code: String, secret: String) async throws -> Account
}

/// The contract over HTTPS. Every request times out after 10 seconds.
public struct HTTPCreditsAPI: CreditsAPI {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let defaultBaseURL = URL(string: "https://graphicmeat.com/api/photobooks/credits")!
    static let timeout: TimeInterval = 10

    public let baseURL: URL
    public let store: StoreKind
    private let transport: Transport

    public init(baseURL: URL = HTTPCreditsAPI.defaultBaseURL, store: StoreKind,
                transport: @escaping Transport = { try await URLSession.shared.data(for: $0) }) {
        self.baseURL = baseURL
        self.store = store
        self.transport = transport
    }

    private struct Empty: Codable {}
    private struct AccountReply: Decodable { let account: Account }
    private struct OffersReply: Decodable { let offers: [ServerOffer] }
    private struct URLReply: Decodable { let url: URL }

    public func createWallet() async throws -> WalletGrant {
        try await send("POST", "wallets", body: Empty?.none)
    }

    public func appleWallet(appTransaction: String) async throws -> WalletGrant {
        try await send("POST", "wallets/apple", body: ["appTransaction": appTransaction])
    }

    public func recoverWallet(code: String) async throws -> WalletGrant {
        try await send("POST", "wallets/recover", body: ["code": code])
    }

    public func resendRecoveryCode(email: String) async throws {
        let _: Empty = try await send("POST", "wallets/recover/resend", body: ["email": email])
    }

    public func account(secret: String) async throws -> Account {
        let reply: AccountReply = try await send("GET", "account", secret: secret, body: Empty?.none)
        return reply.account
    }

    public func submitAppleTransaction(_ transaction: String, secret: String) async throws -> Account {
        let reply: AccountReply = try await send("POST", "apple/transactions", secret: secret,
                                                 body: ["transaction": transaction])
        return reply.account
    }

    public func offers() async throws -> [ServerOffer] {
        let reply: OffersReply = try await send("GET", "offers", body: Empty?.none)
        return reply.offers
    }

    public func checkout(pack: BookPack, currency: String, secret: String) async throws -> URL {
        let reply: URLReply = try await send("POST", "checkout", secret: secret,
                                             body: ["pack": pack.rawValue, "currency": currency])
        return reply.url
    }

    public func unlock(requestID: String, digest: String, secret: String) async throws -> UnlockReply {
        try await send("POST", "unlocks", secret: secret, body: ["requestID": requestID, "digest": digest])
    }

    public func createLinkCode(secret: String) async throws -> LinkCode {
        try await send("POST", "link-codes", secret: secret, body: Empty?.none)
    }

    public func link(code: String, secret: String) async throws -> Account {
        let reply: AccountReply = try await send("POST", "link", secret: secret, body: ["code": code])
        return reply.account
    }

    private struct Envelope: Decodable {
        let ok: Bool?
        let error: String?
    }

    private func send<Body: Encodable, Reply: Decodable>(
        _ method: String, _ path: String, secret: String? = nil, body: Body?
    ) async throws -> Reply {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: Self.timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(store.rawValue, forHTTPHeaderField: "X-PhotoBooks-Store")
        if let secret {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw CreditsError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw CreditsError.unreachable }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        if let code = envelope?.error, CreditsError.contractCodes.contains(code) {
            throw CreditsError.server(code)
        }
        guard (200..<300).contains(http.statusCode), envelope?.ok == true,
              let reply = try? CreditsJSON.decoder.decode(Reply.self, from: data)
        else { throw CreditsError.unreachable }
        return reply
    }
}

/// JSON coding shared by the client, the cache and the fake server. Dates are
/// ISO 8601, with or without fractional seconds (Node's `toISOString()` sends
/// milliseconds, which Foundation's `.iso8601` strategy rejects).
enum CreditsJSON {
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle().parse(text) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date")
        }
        return decoder
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }
}
