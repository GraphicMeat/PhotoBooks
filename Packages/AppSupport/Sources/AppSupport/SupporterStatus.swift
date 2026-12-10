import Foundation

/// Whether this install has donated, which removes the sponsor pages from
/// every export.
public enum SupporterStatus {
    public static let defaultsKey = "photobooks.hasDonated"
    /// The verified Developer ID donation code, kept so it can be shown again.
    public static let codeDefaultsKey = "photobooks.supporterCode"

    public static func isSupporter(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// Squares the flag with the App Store tip history, one entry per tip
    /// transaction: whether it was refunded. Any tip still paid makes a
    /// supporter; refunding every one ends it. An empty history proves
    /// nothing (offline, or a Developer ID donation) and changes nothing. A
    /// redeemed donation code is a Stripe payment the tip history can't see,
    /// so it keeps support.
    public static func reconcile(tipRefunds: [Bool], defaults: UserDefaults = .standard) {
        guard !tipRefunds.isEmpty else { return }
        defaults.set(tipRefunds.contains(false) || savedCode(defaults: defaults) != nil, forKey: defaultsKey)
    }

    /// `photobooks://donated?code=…`: where the Developer ID build lands from
    /// graphicmeat.com's thanks page. Only a code the site signed after Stripe
    /// confirmed the payment counts; the bare link proves nothing. Returns
    /// whether it made this install a supporter.
    @discardableResult
    public static func handle(_ url: URL, defaults: UserDefaults = .standard,
                              publicKey: Data = SupporterCode.productionPublicKey) -> Bool {
        guard url.scheme == "photobooks", url.host() == "donated",
              let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value
        else { return false }
        return redeem(code, defaults: defaults, publicKey: publicKey)
    }

    /// A code the donor pasted (after a reinstall, or on another Mac).
    @discardableResult
    public static func redeem(_ code: String, defaults: UserDefaults = .standard,
                              publicKey: Data = SupporterCode.productionPublicKey) -> Bool {
        guard SupporterCode.isValid(code, publicKey: publicKey) else { return false }
        defaults.set(SupporterCode.normalized(code), forKey: codeDefaultsKey)
        defaults.set(true, forKey: defaultsKey)
        return true
    }

    /// The donation code this install redeemed, if any. Not re-verified: it
    /// was checked when stored.
    public static func savedCode(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: codeDefaultsKey)
    }
}
