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
        /// The account was read, but the prices could not be loaded.
        case pricesUnavailable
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

    /// What this book costs and what is there to pay it.
    struct Cost: Equatable {
        var price = BookPrice.photoBook
        /// Already spent on this same book, before it grew.
        var paid = 0
        var needed = 1
        var booksLeft = 0
        var hasLifetime = false
    }

    var kind: Kind
    var cost = Cost()
    /// "That didn’t work. Try again in a moment." in the note area.
    var showsFailure = false
    /// A credit call started earlier (before the flow was opened again)
    /// still runs: its unlock is not "interrupted".
    var creditCallRunning = false

    /// "The last try was interrupted." with an unfinished unlock.
    var showsInterruptedNote: Bool { kind == .unfinishedUnlock && !creditCallRunning }

    var isSuccess: Bool {
        switch kind {
        case .justUnlocked, .lifetime: true
        default: false
        }
    }

    /// First match wins: success, no photos, unreachable, the recovery code
    /// when an unlock or a balance needs the wallet the server refused
    /// (sideload), an unfinished unlock, credits left, a payment on its way,
    /// a payment problem, the recovery code, "can't check" for an unlimited
    /// account without a valid pass, prices that cannot be loaded, the pack
    /// list.
    static func make(entitlement: BookEntitlement, account: Account?, isUnreachable: Bool,
                     paymentPending: Bool, placed: Int, hasPendingUnlock: Bool, paymentProblem: Bool,
                     refreshError: CreditsError?, storeKind: StoreKind, failure: BookStepFailure?,
                     offersUnavailable: Bool, creditCallRunning: Bool = false,
                     price: BookPrice = .photoBook) -> BookStepState {
        var cost = Cost(price: price, booksLeft: account?.booksLeft ?? 0, hasLifetime: account?.unlimited != nil)
        if case .locked(_, _, _, let paid, let needed) = entitlement { (cost.paid, cost.needed) = (paid, needed) }
        var state = decide(entitlement: entitlement, account: account, isUnreachable: isUnreachable,
                           paymentPending: paymentPending, placed: placed, hasPendingUnlock: hasPendingUnlock,
                           paymentProblem: paymentProblem, refreshError: refreshError, storeKind: storeKind,
                           failure: failure, offersUnavailable: offersUnavailable,
                           creditCallRunning: creditCallRunning, cost: cost)
        state.cost = cost
        return state
    }

    private static func decide(entitlement: BookEntitlement, account: Account?, isUnreachable: Bool,
                               paymentPending: Bool, placed: Int, hasPendingUnlock: Bool, paymentProblem: Bool,
                               refreshError: CreditsError?, storeKind: StoreKind, failure: BookStepFailure?,
                               offersUnavailable: Bool, creditCallRunning: Bool, cost: Cost) -> BookStepState {
        let wasPaid: NewPhotos?
        switch entitlement {
        case .unlimited:
            return BookStepState(kind: .lifetime)
        case .unlocked:
            return BookStepState(kind: .justUnlocked(booksLeft: account?.booksLeft))
        case .locked(let new, let placedNow, let paid, _, _):
            wasPaid = paid ? NewPhotos(new: new, placed: placedNow) : nil
        }
        let failed = failure == .other
        guard placed > 0 else { return BookStepState(kind: .noPhotos, showsFailure: failed) }
        // Using a credit needs a connection; a payment on its way is still shown.
        if (isUnreachable || failure == .unreachable) && !paymentPending {
            return BookStepState(kind: .unreachable)
        }
        let left = account?.booksLeft ?? 0
        // Sideload: the server no longer accepts this Mac's wallet, so
        // neither finishing an unlock nor a known balance can be used.
        let walletRefused = storeKind == .direct && refreshError == .server("unauthorized")
        if walletRefused, hasPendingUnlock || left > 0 {
            return BookStepState(kind: .recoveryCodeNeeded, showsFailure: failed)
        }
        // A call that runs is the pending one. With credits left it shows as
        // "Has credits" with progress; at balance 0 as the unfinished unlock.
        if hasPendingUnlock, !(creditCallRunning && left >= cost.needed) {
            return BookStepState(kind: .unfinishedUnlock, showsFailure: failed, creditCallRunning: creditCallRunning)
        }
        if left >= cost.needed {
            let kind: Kind = wasPaid.map { .newBook($0, booksLeft: left) } ?? .hasCredits(booksLeft: left)
            return BookStepState(kind: kind, showsFailure: failed)
        }
        if paymentPending { return BookStepState(kind: .paymentOnItsWay, showsFailure: failed) }
        if paymentProblem { return BookStepState(kind: .paymentProblem, showsFailure: failed) }
        if walletRefused { return BookStepState(kind: .recoveryCodeNeeded, showsFailure: failed) }
        // Unlimited without a pass valid now: never the pack list, which
        // would offer Lifetime again. Try again reads a new pass.
        // Lifetime does not cover the other books: those need a pack.
        if account?.unlimited != nil, cost.price == .photoBook { return BookStepState(kind: .unreachable) }
        if offersUnavailable { return BookStepState(kind: .pricesUnavailable) }
        return BookStepState(kind: .needsCredits(newBook: wasPaid), showsFailure: failed)
    }

    /// The state for this export and account right now. While this step's
    /// own credit call runs, the screen keeps the state it had when the
    /// button was pressed; success and lifetime show at once.
    @MainActor
    static func current(model: ExportModel, credits: CreditsAccount, storeKind: StoreKind,
                        controller: BookStepController) -> BookStepState {
        let now = make(entitlement: model.entitlement, account: credits.account,
                       isUnreachable: credits.isUnreachable, paymentPending: credits.paymentPending,
                       placed: model.book.placedFingerprints.count, hasPendingUnlock: model.hasPendingUnlock,
                       paymentProblem: credits.paymentProblem != nil, refreshError: credits.refreshError,
                       storeKind: storeKind,
                       failure: controller.visibleFailure(updatedAt: credits.updatedAt, callRunning: model.isUsingCredit),
                       offersUnavailable: controller.offers == .unavailable,
                       creditCallRunning: model.isUsingCredit, price: model.book.price)
        if controller.busy == .credit, let pressed = controller.pressedKind, !now.isSuccess {
            return BookStepState(kind: pressed, cost: now.cost)
        }
        return now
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
    /// The price of one book in a pack of several, rounded up to the
    /// currency's smallest unit (the cent, or the yen), in the same
    /// currency: never less than people pay. Exact divisions stay exact
    /// (12.00 / 3 = 4.00). Nil for one book and for lifetime.
    func pricePerBook(locale: Locale = .current) -> String? {
        guard let count = pack.bookCount, count > 1 else { return nil }
        var exact = price / Decimal(count)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, Self.fractionDigits(currencyCode), .up)
        return rounded.formatted(.currency(code: currencyCode).locale(locale))
    }

    /// The whole percent saved against buying the same books one by one at
    /// the 1-book offer's price, from the loaded offers only, rounded down
    /// so it never promises too much. Nil for 1 book and lifetime, without
    /// a 1-book offer in the same currency, or below 1 percent.
    func discountPercent(among offers: [PackOffer]) -> Int? {
        guard let count = pack.bookCount, count > 1,
              let single = offers.first(where: { $0.pack == .books1 }),
              single.currencyCode == currencyCode, single.price > 0 else { return nil }
        let full = single.price * Decimal(count)
        var percent = (1 - price / full) * 100
        var whole = Decimal()
        NSDecimalRound(&whole, &percent, 0, .down)
        let value = NSDecimalNumber(decimal: whole).intValue
        return value >= 1 ? value : nil
    }

    /// The saving as the locale writes a percent, or nil.
    func saving(among offers: [PackOffer], locale: Locale = .current) -> String? {
        discountPercent(among: offers).map { (Decimal($0) / 100).formatted(.percent.locale(locale)) }
    }

    private static func fractionDigits(_ currencyCode: String) -> Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        return formatter.maximumFractionDigits
    }
}

/// The book step's buttons, decided from the state and the calls that run.
/// The view only draws them.
struct BookStepFooter: Equatable {
    enum Role: Equatable {
        case cancel
        /// "Continue" after unlocking or with lifetime.
        case continueExport
        case continueWithSponsorPages
        case useCredit
        /// "Try again" when the books cannot be checked: reads the account again.
        case tryAgain
        /// "Try again" for an unfinished unlock: uses the credit call.
        case finishUnlock
        case contactUs
        case openProfile
    }

    struct Button: Equatable {
        var role: Role
        var prominent = false
        var isDefault = false
        var enabled = true
        var running = false
    }

    var buttons: [Button]
    /// May a pack be bought now.
    var buyEnabled: Bool

    var roles: [Role] { buttons.map(\.role) }

    static func make(state: BookStepState, busy: BookStepController.Busy?, isUsingCredit: Bool,
                     isBuyingElsewhere: Bool, walletChanging: Bool = false,
                     canOpenProfile: Bool) -> BookStepFooter {
        let creditRunning = busy == .credit || isUsingCredit
        // A restore, link or recovery from "Books and purchases" changes the
        // wallet: no credit is used and nothing is bought meanwhile.
        let anyRunning = busy != nil || isUsingCredit || walletChanging
        // Never the default action, and not while a credit is being used:
        // the export would start locked. Prominent only where it is the one
        // way on (below).
        var sponsorPages = Button(role: .continueWithSponsorPages, enabled: !creditRunning)
        var buttons = [Button(role: .cancel)]
        switch state.kind {
        case .justUnlocked, .lifetime:
            buttons.append(Button(role: .continueExport, prominent: true, isDefault: true, enabled: !creditRunning))
        case .hasCredits, .newBook:
            buttons += [sponsorPages,
                        Button(role: .useCredit, prominent: true, enabled: !anyRunning, running: creditRunning)]
        case .unreachable, .pricesUnavailable:
            buttons += [sponsorPages,
                        Button(role: .tryAgain, prominent: true, isDefault: true, enabled: !anyRunning,
                               running: busy == .refresh)]
        case .unfinishedUnlock:
            buttons += [sponsorPages,
                        Button(role: .finishUnlock, prominent: true, enabled: !anyRunning, running: creditRunning)]
        case .paymentProblem:
            buttons += [sponsorPages, Button(role: .contactUs, prominent: true)]
        case .recoveryCodeNeeded:
            buttons.append(sponsorPages)
            if canOpenProfile { buttons.append(Button(role: .openProfile, prominent: true)) }
        case .noPhotos, .needsCredits, .paymentOnItsWay:
            sponsorPages.prominent = true
            buttons.append(sponsorPages)
        }
        return BookStepFooter(buttons: buttons, buyEnabled: !anyRunning && !isBuyingElsewhere)
    }
}
