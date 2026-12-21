import Foundation

/// The sideload build's storefront: a wallet from `POST /wallets`, prices
/// from `/offers`, and payment on the website's Stripe checkout page. It never
/// touches StoreKit.
public struct DirectStorefront: Storefront {
    public var kind: StoreKind { .direct }

    /// `EUR` or `GBP` when that is this Mac's currency, otherwise `USD`.
    public let currency: String
    private let api: any CreditsAPI
    private let open: @Sendable (URL) async -> Void

    /// - Parameter open: Opens the checkout page in the browser. Only https
    ///   pages are ever passed to it.
    public init(api: any CreditsAPI, locale: Locale = .current, open: @escaping @Sendable (URL) async -> Void) {
        self.api = api
        self.open = open
        currency = locale.currency.map(\.identifier).flatMap { ["EUR", "GBP"].contains($0) ? $0 : nil } ?? "USD"
    }

    public func offers() async throws -> [PackOffer] {
        let currency = currency
        return try await api.offers().map { offer in
            let amount = switch currency {
            case "EUR": offer.eur
            case "GBP": offer.gbp
            default: offer.usd
            }
            let price = Decimal(amount) / 100
            return PackOffer(pack: offer.pack, price: price, currencyCode: currency,
                             displayPrice: price.formatted(.currency(code: currency)))
        }
    }

    public func obtainWallet() async throws -> WalletGrant {
        try await api.createWallet()
    }

    /// Opens the checkout page. Nothing is paid yet: the credits arrive
    /// through Stripe's message to the server. The contract names currencies
    /// in lowercase (`eur`), as Stripe does.
    public func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        let url = try await api.checkout(pack: pack, currency: currency.lowercased(), secret: wallet.secret)
        guard url.scheme?.lowercased() == "https" else { throw CreditsError.unreachable }
        await open(url)
        return .openURL(url)
    }
}
