import Credits
import Foundation
import ModelLayer

/// Why the last action on the book step failed, as the step shows it.
enum BookStepFailure: Equatable, Sendable {
    /// The server could not be reached: "Can’t check your books".
    case unreachable
    /// Anything else: one short line, and the screen stays usable.
    case other
}

/// What the book step shows: decided from the book, the account and the
/// last failure, nothing else.
struct BookStepState: Equatable {
    struct NewPhotos: Equatable {
        var new: Int
        var placed: Int
    }

    enum Kind: Equatable {
        /// Unlocked on this step. `booksLeft` is nil before the first balance.
        case justUnlocked(booksLeft: Int?)
        case lifetime
        case noPhotos
        case unreachable
        /// An unlock was sent but its answer never came.
        case unfinishedUnlock
        case hasCredits(booksLeft: Int)
        /// Paid before, too many photos are new, and credits are left.
        case newBook(NewPhotos, booksLeft: Int)
        case paymentOnItsWay
        case paymentProblem
        /// Sideload build: the server no longer knows this Mac's wallet.
        case recoveryCodeNeeded
        /// The pack list. `newBook` when the book was paid before.
        case needsCredits(newBook: NewPhotos?)
    }

    var kind: Kind
    /// "That didn’t work. Try again in a moment." in the note area.
    var showsFailure = false

    /// First match wins: success, no photos, unreachable, an unfinished
    /// unlock, credits left, a payment on its way, a payment problem, the
    /// recovery code, the pack list.
    static func make(entitlement: BookEntitlement, account: Account?, isUnreachable: Bool,
                     paymentPending: Bool, placed: Int, hasPendingUnlock: Bool, paymentProblem: Bool,
                     refreshError: CreditsError?, storeKind: StoreKind, failure: BookStepFailure?,
                     offersUnavailable: Bool) -> BookStepState {
        let wasPaid: NewPhotos?
        switch entitlement {
        case .unlimited:
            return BookStepState(kind: .lifetime)
        case .unlocked:
            return BookStepState(kind: .justUnlocked(booksLeft: account?.booksLeft))
        case .locked(let new, let placedNow, let paid):
            wasPaid = paid ? NewPhotos(new: new, placed: placedNow) : nil
        }
        let failed = failure == .other
        guard placed > 0 else { return BookStepState(kind: .noPhotos, showsFailure: failed) }
        // Using a credit needs a connection; a payment on its way is still shown.
        if (isUnreachable || failure == .unreachable) && !paymentPending {
            return BookStepState(kind: .unreachable)
        }
        if hasPendingUnlock { return BookStepState(kind: .unfinishedUnlock, showsFailure: failed) }
        let left = account?.booksLeft ?? 0
        if left > 0 {
            let kind: Kind = wasPaid.map { .newBook($0, booksLeft: left) } ?? .hasCredits(booksLeft: left)
            return BookStepState(kind: kind, showsFailure: failed)
        }
        if paymentPending { return BookStepState(kind: .paymentOnItsWay, showsFailure: failed) }
        if paymentProblem { return BookStepState(kind: .paymentProblem, showsFailure: failed) }
        if storeKind == .direct, refreshError == .server("unauthorized") {
            return BookStepState(kind: .recoveryCodeNeeded, showsFailure: failed)
        }
        if offersUnavailable { return BookStepState(kind: .unreachable) }
        return BookStepState(kind: .needsCredits(newBook: wasPaid), showsFailure: failed)
    }

    /// The state for this export and account right now.
    @MainActor
    static func current(model: ExportModel, credits: CreditsAccount, storeKind: StoreKind,
                        controller: BookStepController) -> BookStepState {
        make(entitlement: model.entitlement, account: credits.account, isUnreachable: credits.isUnreachable,
             paymentPending: credits.paymentPending, placed: model.book.placedFingerprints.count,
             hasPendingUnlock: model.hasPendingUnlock, paymentProblem: credits.paymentProblem != nil,
             refreshError: credits.refreshError, storeKind: storeKind, failure: controller.failure,
             offersUnavailable: controller.offers == .unavailable)
    }
}

extension BookPack {
    /// How many books the pack holds; nil for lifetime.
    var bookCount: Int? {
        switch self {
        case .books1: 1
        case .books3: 3
        case .books10: 10
        case .lifetime: nil
        }
    }
}

extension PackOffer {
    /// The price of one book in a pack of several, rounded down to the
    /// currency's smallest unit (the cent, or the yen), in the same
    /// currency. Nil for one book and for lifetime.
    func pricePerBook(locale: Locale = .current) -> String? {
        guard let count = pack.bookCount, count > 1 else { return nil }
        var exact = price / Decimal(count)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, Self.fractionDigits(currencyCode), .down)
        return rounded.formatted(.currency(code: currencyCode).locale(locale))
    }

    private static func fractionDigits(_ currencyCode: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        return formatter.maximumFractionDigits
    }
}
