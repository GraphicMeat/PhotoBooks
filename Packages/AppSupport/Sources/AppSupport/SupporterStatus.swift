import Foundation

/// Whether this install has donated, which removes the sponsor pages from
/// every export.
public enum SupporterStatus {
    public static let defaultsKey = "photobooks.hasDonated"

    public static func isSupporter(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// Squares the flag with the App Store tip history, one entry per tip
    /// transaction: whether it was refunded. Any tip still paid makes a
    /// supporter; refunding every one ends it. An empty history proves
    /// nothing (offline, or a Developer ID donation) and changes nothing.
    public static func reconcile(tipRefunds: [Bool], defaults: UserDefaults = .standard) {
        guard !tipRefunds.isEmpty else { return }
        defaults.set(tipRefunds.contains(false), forKey: defaultsKey)
    }

    /// `photobooks://donated`: where the Developer ID build lands after Stripe
    /// confirms a donation. Returns whether the link was this one.
    @discardableResult
    public static func handle(_ url: URL, defaults: UserDefaults = .standard) -> Bool {
        guard url.scheme == "photobooks", url.host() == "donated" else { return false }
        defaults.set(true, forKey: defaultsKey)
        return true
    }
}
