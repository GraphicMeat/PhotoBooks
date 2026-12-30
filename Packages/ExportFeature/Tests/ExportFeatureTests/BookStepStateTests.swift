import Credits
import Foundation
import Testing
@testable import ExportFeature

@Suite struct BookStepStateTests {
    private static let locked = BookEntitlement.locked(newPhotos: 48, placed: 48, wasPaid: false)
    private static let paidBefore = BookEntitlement.locked(newPhotos: 30, placed: 48, wasPaid: true)

    private func account(_ books: Int) -> Account {
        Account(walletID: "w", environment: .production, booksLeft: books, unlimited: nil, pass: nil, history: [])
    }

    /// The state for a locked book with 48 placed photos, unless a test says otherwise.
    private func state(_ entitlement: BookEntitlement = locked, books: Int? = 0, isUnreachable: Bool = false,
                       paymentPending: Bool = false, placed: Int = 48, hasPendingUnlock: Bool = false,
                       paymentProblem: Bool = false, refreshError: CreditsError? = nil,
                       storeKind: StoreKind = .appStore, failure: BookStepFailure? = nil,
                       offersUnavailable: Bool = false, creditCallRunning: Bool = false) -> BookStepState {
        BookStepState.make(entitlement: entitlement, account: books.map(account),
                           isUnreachable: isUnreachable, paymentPending: paymentPending, placed: placed,
                           hasPendingUnlock: hasPendingUnlock, paymentProblem: paymentProblem,
                           refreshError: refreshError, storeKind: storeKind, failure: failure,
                           offersUnavailable: offersUnavailable, creditCallRunning: creditCallRunning)
    }

    // MARK: - One case per state

    @Test func aBookUnlockedOnTheStepIsPaid() {
        #expect(state(.unlocked(newPhotos: 0), books: 2).kind == .justUnlocked(booksLeft: 2))
        #expect(state(.unlocked(newPhotos: 0), books: nil).kind == .justUnlocked(booksLeft: nil))
    }

    @Test func lifetimeCoversEveryBook() {
        #expect(state(.unlimited, books: 0).kind == .lifetime)
    }

    @Test func aBookWithoutPhotosOffersNoCredit() {
        let empty = BookEntitlement.locked(newPhotos: 0, placed: 0, wasPaid: false)
        #expect(state(empty, books: 3, placed: 0).kind == .noPhotos)
    }

    @Test func anUnreachableServerCannotCheckTheBooks() {
        #expect(state(books: 3, isUnreachable: true).kind == .unreachable)
        #expect(state(books: 3, failure: .unreachable).kind == .unreachable)
    }

    @Test func anInterruptedUnlockIsFinishedFirst() {
        #expect(state(books: 2, hasPendingUnlock: true).kind == .unfinishedUnlock)
    }

    /// Unlimited, but no pass valid right now (clock skew, a donor without
    /// one): never the pack list with Lifetime in it.
    @Test func anUnlimitedAccountWithoutAValidPassCannotCheckTheBooks() {
        for unlimited in [Account.Unlimited.lifetime, .donor] {
            for offersUnavailable in [false, true] {
                let account = Account(walletID: "w", environment: .production, booksLeft: 0, unlimited: unlimited,
                                      pass: nil, history: [])
                let state = BookStepState.make(
                    entitlement: Self.locked, account: account, isUnreachable: false, paymentPending: false,
                    placed: 48, hasPendingUnlock: false, paymentProblem: false, refreshError: nil,
                    storeKind: .appStore, failure: nil, offersUnavailable: offersUnavailable)
                #expect(state.kind == .unreachable)
            }
        }
    }

    @Test func creditsLeftOfferOne() {
        #expect(state(books: 3).kind == .hasCredits(booksLeft: 3))
    }

    @Test func tooManyNewPhotosWithCreditsLeftOffersAnother() {
        #expect(state(Self.paidBefore, books: 2).kind
                == .newBook(BookStepState.NewPhotos(new: 30, placed: 48), booksLeft: 2))
    }

    @Test func aPaymentOnItsWayIsShown() {
        #expect(state(books: 0, paymentPending: true).kind == .paymentOnItsWay)
    }

    @Test func aRefusedPaymentAsksToContactUs() {
        #expect(state(books: 0, paymentProblem: true).kind == .paymentProblem)
    }

    @Test func theSideloadBuildAsksForTheRecoveryCode() {
        #expect(state(books: 0, refreshError: .server("unauthorized"), storeKind: .direct).kind
                == .recoveryCodeNeeded)
        // The App Store build gets its wallet again by itself.
        #expect(state(books: 0, refreshError: .server("unauthorized"), storeKind: .appStore).kind
                == .needsCredits(newBook: nil))
    }

    /// The balance of a wallet the server no longer accepts cannot be
    /// spent: the sideload build asks for the code even with books left.
    @Test func theRecoveryCodeWinsOverAnUnusableBalance() {
        #expect(state(books: 2, refreshError: .server("unauthorized"), storeKind: .direct).kind
                == .recoveryCodeNeeded)
        #expect(state(books: 2, refreshError: .server("unauthorized"), storeKind: .appStore).kind
                == .hasCredits(booksLeft: 2))
        // Finishing an unlock needs the wallet too.
        #expect(state(books: 0, hasPendingUnlock: true, refreshError: .server("unauthorized"),
                      storeKind: .direct).kind == .recoveryCodeNeeded)
        #expect(state(books: 0, hasPendingUnlock: true, refreshError: .server("unauthorized"),
                      storeKind: .appStore).kind == .unfinishedUnlock)
        // A payment on its way still comes first at balance 0.
        #expect(state(books: 0, paymentPending: true, refreshError: .server("unauthorized"),
                      storeKind: .direct).kind == .paymentOnItsWay)
    }

    @Test func noCreditsShowsThePacks() {
        #expect(state(books: 0).kind == .needsCredits(newBook: nil))
        #expect(state(books: nil).kind == .needsCredits(newBook: nil))
    }

    @Test func tooManyNewPhotosWithoutCreditsShowsThePacks() {
        #expect(state(Self.paidBefore, books: 0).kind
                == .needsCredits(newBook: BookStepState.NewPhotos(new: 30, placed: 48)))
    }

    @Test func packsThatCannotBeLoadedSaySo() {
        #expect(state(books: 0, offersUnavailable: true).kind == .pricesUnavailable)
        // Unreachable still says unreachable.
        #expect(state(books: 0, isUnreachable: true, offersUnavailable: true).kind == .unreachable)
        // Not needed with credits left.
        #expect(state(books: 1, offersUnavailable: true).kind == .hasCredits(booksLeft: 1))
    }

    // MARK: - Order

    @Test func successWinsOverEverything() {
        #expect(state(.unlocked(newPhotos: 1), books: 1, isUnreachable: true, paymentPending: true,
                      hasPendingUnlock: true, paymentProblem: true, failure: .other).kind
                == .justUnlocked(booksLeft: 1))
        #expect(state(.unlimited, isUnreachable: true, placed: 0).kind == .lifetime)
    }

    @Test func noPhotosWinsOverUnreachable() {
        let empty = BookEntitlement.locked(newPhotos: 0, placed: 0, wasPaid: false)
        #expect(state(empty, books: 3, isUnreachable: true, placed: 0, hasPendingUnlock: true).kind == .noPhotos)
    }

    @Test func unreachableWinsOverAnInterruptedUnlockAndCredits() {
        #expect(state(books: 3, isUnreachable: true, hasPendingUnlock: true).kind == .unreachable)
    }

    @Test func aPendingPaymentWhileUnreachableIsStillOnItsWay() {
        #expect(state(books: 0, isUnreachable: true, paymentPending: true).kind == .paymentOnItsWay)
    }

    @Test func anInterruptedUnlockAtBalanceZeroIsFinishedNotSold() {
        #expect(state(books: 0, hasPendingUnlock: true).kind == .unfinishedUnlock)
        #expect(state(books: 0, hasPendingUnlock: true, paymentProblem: true).kind == .unfinishedUnlock)
    }

    @Test func aPaymentProblemNeverBlocksCreditsLeft() {
        #expect(state(books: 2, paymentProblem: true).kind == .hasCredits(booksLeft: 2))
        #expect(state(Self.paidBefore, books: 2, paymentProblem: true).kind
                == .newBook(BookStepState.NewPhotos(new: 30, placed: 48), booksLeft: 2))
    }

    @Test func aPendingPaymentComesBeforeAPaymentProblem() {
        #expect(state(books: 0, paymentPending: true, paymentProblem: true).kind == .paymentOnItsWay)
    }

    @Test func aPaymentProblemComesBeforeTheRecoveryCode() {
        #expect(state(books: 0, paymentProblem: true, refreshError: .server("unauthorized"),
                      storeKind: .direct).kind == .paymentProblem)
    }

    /// The photos were replaced while the credit call ran: the receipt paid
    /// for the old ones, and the book is locked again.
    @Test func aBookLockedAgainAfterUnlockingShowsItsLockedState() {
        #expect(state(Self.paidBefore, books: 1).kind
                == .newBook(BookStepState.NewPhotos(new: 30, placed: 48), booksLeft: 1))
    }

    // MARK: - The failure line

    @Test func anOtherFailureKeepsTheScreenAndAddsALine() {
        let failed = state(books: 2, failure: .other)
        #expect(failed.kind == .hasCredits(booksLeft: 2))
        #expect(failed.showsFailure)
        #expect(!state(books: 2).showsFailure)
        #expect(!state(.unlocked(newPhotos: 0), books: 1, failure: .other).showsFailure)
    }

    // MARK: - Prices

    private func offer(_ pack: BookPack, _ price: Decimal, _ currency: String) -> PackOffer {
        PackOffer(pack: pack, price: price, currencyCode: currency, displayPrice: "\(price)")
    }

    /// How this locale writes an amount in this currency.
    private func money(_ amount: String, _ currency: String, _ locale: Locale) -> String {
        Decimal(string: amount)!.formatted(.currency(code: currency).locale(locale))
    }

    // MARK: - Discount against single books

    private func eur(_ amount: String) -> Decimal { Decimal(string: amount)! }

    private var todayInEuros: [PackOffer] {
        [offer(.books1, eur("4.99"), "EUR"), offer(.books3, eur("12.00"), "EUR"),
         offer(.books10, eur("24.99"), "EUR"), offer(.lifetime, eur("99.99"), "EUR")]
    }

    @Test func todaysEuroPacksSave19And49Percent() {
        let offers = todayInEuros
        // 12.00 against 14.97, 24.99 against 49.90, rounded down.
        #expect(offers[1].discountPercent(among: offers) == 19)
        #expect(offers[2].discountPercent(among: offers) == 49)
        #expect(offers[0].discountPercent(among: offers) == nil)
        #expect(offers[3].discountPercent(among: offers) == nil)
    }

    @Test func todaysDollarPacksSave19And49Percent() {
        let offers = [offer(.books1, eur("4.99"), "USD"), offer(.books3, eur("12.00"), "USD"),
                      offer(.books10, eur("24.99"), "USD")]
        #expect(offers[1].discountPercent(among: offers) == 19)
        #expect(offers[2].discountPercent(among: offers) == 49)
    }

    @Test func yenPacks() {
        let offers = [offer(.books1, 800, "JPY"), offer(.books3, 1600, "JPY"), offer(.books10, 3900, "JPY")]
        // 1600 against 2400: 33.3 → 33. 3900 against 8000: 51.25 → 51.
        #expect(offers[1].discountPercent(among: offers) == 33)
        #expect(offers[2].discountPercent(among: offers) == 51)
    }

    @Test func anExactHalfIsFiftyPercent() {
        let offers = [offer(.books1, eur("4.99"), "EUR"), offer(.books10, eur("24.95"), "EUR")]
        #expect(offers[1].discountPercent(among: offers) == 50)
    }

    @Test func noSinglePriceNoDiscount() {
        let offers = [offer(.books3, eur("12.00"), "EUR"), offer(.books10, eur("24.99"), "EUR")]
        #expect(offers[0].discountPercent(among: offers) == nil)
        #expect(offers[1].discountPercent(among: offers) == nil)
    }

    @Test func anotherCurrencyNoDiscount() {
        let offers = [offer(.books1, eur("4.99"), "USD"), offer(.books3, eur("12.00"), "EUR")]
        #expect(offers[1].discountPercent(among: offers) == nil)
    }

    @Test func aPackDearerThanSingleBooksShowsNoDiscount() {
        let offers = [offer(.books1, eur("4.99"), "EUR"), offer(.books3, eur("15.99"), "EUR")]
        #expect(offers[1].discountPercent(among: offers) == nil)
        let same = [offer(.books1, eur("4.99"), "EUR"), offer(.books3, eur("14.97"), "EUR")]
        #expect(same[1].discountPercent(among: same) == nil)
    }

    @Test func belowOnePercentShowsNoDiscount() {
        // 14.90 against 14.97: 0.47 %.
        let offers = [offer(.books1, eur("4.99"), "EUR"), offer(.books3, eur("14.90"), "EUR")]
        #expect(offers[1].discountPercent(among: offers) == nil)
        // 14.82 against 14.97: 1.002 % → 1.
        let one = [offer(.books1, eur("4.99"), "EUR"), offer(.books3, eur("14.82"), "EUR")]
        #expect(one[1].discountPercent(among: one) == 1)
    }

    @Test func theSavingIsWrittenForTheLocale() {
        let offers = todayInEuros
        #expect(offers.map { $0.saving(among: offers, locale: Locale(identifier: "en_IE")) } == [nil, "19%", "49%", nil])
        let german = Locale(identifier: "de_DE")
        #expect(offers[1].saving(among: offers, locale: german) == (Decimal(19) / 100).formatted(.percent.locale(german)))
        // Without a single book's price there is nothing to compare with.
        #expect(offers[1].saving(among: [offers[1]]) == nil)
    }

    @Test func pricePerBookInEuros() {
        let locale = Locale(identifier: "de_DE")
        #expect(offer(.books3, Decimal(string: "12.00")!, "EUR").pricePerBook(locale: locale) == money("4.00", "EUR", locale))
        // 2.499 rounds up to the cent, as on the approved screen.
        #expect(offer(.books10, Decimal(string: "24.99")!, "EUR").pricePerBook(locale: locale) == money("2.50", "EUR", locale))
    }

    @Test func pricePerBookInDollars() {
        let locale = Locale(identifier: "en_US")
        #expect(offer(.books3, Decimal(string: "12.00")!, "USD").pricePerBook(locale: locale) == "$4.00")
        #expect(offer(.books10, Decimal(string: "24.99")!, "USD").pricePerBook(locale: locale) == "$2.50")
        // 3.3333 rounds up: never less than the real price.
        #expect(offer(.books3, Decimal(string: "10.00")!, "USD").pricePerBook(locale: locale) == "$3.34")
        // An exact division stays exact, never up to the next cent.
        #expect(offer(.books10, Decimal(string: "25.00")!, "USD").pricePerBook(locale: locale) == "$2.50")
    }

    @Test func pricePerBookWithoutDecimals() {
        let locale = Locale(identifier: "ja_JP")
        #expect(offer(.books3, 2000, "JPY").pricePerBook(locale: locale) == money("667", "JPY", locale))
        #expect(offer(.books10, 3999, "JPY").pricePerBook(locale: locale) == money("400", "JPY", locale))
        #expect(offer(.books3, 3000, "JPY").pricePerBook(locale: locale) == money("1000", "JPY", locale))
        // A yen amount is never shown with decimals.
        #expect(offer(.books3, 1000, "JPY").pricePerBook(locale: locale)?.contains("333.") == false)
    }

    @Test func singleBooksAndLifetimeHaveNoPricePerBook() {
        #expect(offer(.books1, Decimal(string: "3.99")!, "EUR").pricePerBook(locale: Locale(identifier: "en_IE")) == nil)
        #expect(offer(.lifetime, Decimal(string: "99.99")!, "EUR").pricePerBook(locale: Locale(identifier: "en_IE")) == nil)
    }

    // MARK: - A credit call that started earlier

    @Test func aRunningCallAtBalanceZeroShowsTheUnlockWithoutInterrupted() {
        let running = state(books: 0, hasPendingUnlock: true, creditCallRunning: true)
        #expect(running.kind == .unfinishedUnlock)
        #expect(!running.showsInterruptedNote)
        let interrupted = state(books: 0, hasPendingUnlock: true)
        #expect(interrupted.kind == .unfinishedUnlock)
        #expect(interrupted.showsInterruptedNote)
    }

    @Test func aRunningCallWithCreditsLeftShowsHasCredits() {
        #expect(state(books: 2, hasPendingUnlock: true, creditCallRunning: true).kind == .hasCredits(booksLeft: 2))
        #expect(state(Self.paidBefore, books: 2, hasPendingUnlock: true, creditCallRunning: true).kind
                == .newBook(BookStepState.NewPhotos(new: 30, placed: 48), booksLeft: 2))
        #expect(state(books: 2, hasPendingUnlock: true).kind == .unfinishedUnlock)
    }

    // MARK: - Footer

    private static let allKinds: [BookStepState.Kind] = [
        .justUnlocked(booksLeft: 1), .lifetime, .noPhotos, .unreachable, .pricesUnavailable, .unfinishedUnlock,
        .hasCredits(booksLeft: 2), .newBook(.init(new: 30, placed: 48), booksLeft: 2), .paymentOnItsWay,
        .paymentProblem, .recoveryCodeNeeded, .needsCredits(newBook: nil),
    ]

    private func footer(_ kind: BookStepState.Kind, busy: BookStepController.Busy? = nil, isUsingCredit: Bool = false,
                        isBuyingElsewhere: Bool = false, canOpenProfile: Bool = true) -> BookStepFooter {
        .make(state: BookStepState(kind: kind), busy: busy, isUsingCredit: isUsingCredit,
              isBuyingElsewhere: isBuyingElsewhere, canOpenProfile: canOpenProfile)
    }

    @Test func theButtonsOfEveryStateInOrder() {
        #expect(footer(.justUnlocked(booksLeft: 1)).roles == [.cancel, .continueExport])
        #expect(footer(.lifetime).roles == [.cancel, .continueExport])
        #expect(footer(.noPhotos).roles == [.cancel, .continueWithSponsorPages])
        #expect(footer(.unreachable).roles == [.cancel, .continueWithSponsorPages, .tryAgain])
        #expect(footer(.pricesUnavailable).roles == [.cancel, .continueWithSponsorPages, .tryAgain])
        #expect(footer(.unfinishedUnlock).roles == [.cancel, .continueWithSponsorPages, .finishUnlock])
        #expect(footer(.hasCredits(booksLeft: 2)).roles == [.cancel, .continueWithSponsorPages, .useCredit])
        #expect(footer(.newBook(.init(new: 30, placed: 48), booksLeft: 2)).roles
                == [.cancel, .continueWithSponsorPages, .useCredit])
        #expect(footer(.paymentOnItsWay).roles == [.cancel, .continueWithSponsorPages])
        #expect(footer(.paymentProblem).roles == [.cancel, .continueWithSponsorPages, .contactUs])
        #expect(footer(.recoveryCodeNeeded).roles == [.cancel, .continueWithSponsorPages, .openProfile])
        #expect(footer(.needsCredits(newBook: nil)).roles == [.cancel, .continueWithSponsorPages])
    }

    @Test(arguments: allKinds)
    func sponsorPagesAndSpendingAreNeverTheDefault(_ kind: BookStepState.Kind) {
        let buttons = footer(kind).buttons
        for button in buttons where button.role == .continueWithSponsorPages || button.role == .cancel {
            #expect(!button.isDefault)
        }
        // Blue only where it is the one way on.
        let others = buttons.filter { $0.role != .continueWithSponsorPages && $0.role != .cancel }
        for button in buttons where button.role == .continueWithSponsorPages {
            #expect(button.prominent == (others.isEmpty && kind != .recoveryCodeNeeded))
        }
        #expect(buttons.first { $0.role == .cancel }?.prominent == false)
        for button in buttons where button.role == .useCredit || button.role == .finishUnlock {
            #expect(!button.isDefault)
        }
        // At most one prominent and one default button.
        #expect(buttons.filter(\.prominent).count <= 1)
        #expect(buttons.filter(\.isDefault).count <= 1)
        #expect(buttons.allSatisfy { $0.enabled && !$0.running })
    }

    @Test func theDefaultActionOnlyContinuesOrTriesAgain() {
        for kind in Self.allKinds {
            let defaults = footer(kind).buttons.filter(\.isDefault).map(\.role)
            #expect(defaults.allSatisfy { $0 == .continueExport || $0 == .tryAgain })
        }
        #expect(footer(.lifetime).button(.continueExport)?.isDefault == true)
        #expect(footer(.unreachable).button(.tryAgain)?.isDefault == true)
    }

    @Test(arguments: [BookStepState.Kind.hasCredits(booksLeft: 2), .unfinishedUnlock])
    func aCreditCallDisablesContinueAndShowsProgress(_ kind: BookStepState.Kind) {
        for (busy, usingCredit) in [(BookStepController.Busy.credit, false), (nil, true)] {
            let footer = footer(kind, busy: busy, isUsingCredit: usingCredit)
            #expect(footer.button(.continueWithSponsorPages)?.enabled == false)
            let spend = footer.button(kind == .unfinishedUnlock ? .finishUnlock : .useCredit)
            #expect(spend?.running == true)
            #expect(spend?.enabled == false)
            #expect(footer.button(.cancel)?.enabled == true, "a slow call never traps anyone")
            #expect(!footer.buyEnabled)
        }
    }

    @Test func aRefreshOrPurchaseLeavesContinueUsable() {
        let refreshing = footer(.unreachable, busy: .refresh)
        #expect(refreshing.button(.tryAgain)?.running == true)
        #expect(refreshing.button(.tryAgain)?.enabled == false)
        #expect(refreshing.button(.continueWithSponsorPages)?.enabled == true)
        let buying = footer(.needsCredits(newBook: nil), busy: .buy(.books3))
        #expect(!buying.buyEnabled)
        #expect(buying.button(.continueWithSponsorPages)?.enabled == true)
        let refreshingCredits = footer(.hasCredits(booksLeft: 1), busy: .refresh)
        #expect(refreshingCredits.button(.useCredit)?.enabled == false)
        #expect(refreshingCredits.button(.useCredit)?.running == false)
    }

    @Test func buyingIsEnabledOnlyWhenNothingRuns() {
        #expect(footer(.needsCredits(newBook: nil)).buyEnabled)
        #expect(!footer(.needsCredits(newBook: nil), isBuyingElsewhere: true).buyEnabled)
        #expect(!footer(.needsCredits(newBook: nil), busy: .refresh).buyEnabled)
        #expect(!footer(.needsCredits(newBook: nil), isUsingCredit: true).buyEnabled)
    }

    @Test func theRecoveryCodeButtonNeedsTheProfile() {
        #expect(footer(.recoveryCodeNeeded, canOpenProfile: false).roles == [.cancel, .continueWithSponsorPages])
        #expect(footer(.recoveryCodeNeeded, canOpenProfile: true).button(.openProfile)?.prominent == true)
    }

    // MARK: - Books that cost more than one credit

    private func proState(books: Int, unlimited: Account.Unlimited? = nil, paid: Int = 0, needed: Int = 4) -> BookStepState {
        let account = Account(walletID: "w", environment: .production, booksLeft: books, unlimited: unlimited,
                              pass: nil, history: [])
        return BookStepState.make(
            entitlement: .locked(newPhotos: 48, placed: 48, wasPaid: false, creditsPaid: paid, creditsNeeded: needed),
            account: account, isUnreachable: false, paymentPending: false, placed: 48, hasPendingUnlock: false,
            paymentProblem: false, refreshError: nil, storeKind: .appStore, failure: nil, offersUnavailable: false,
            price: .customSize)
    }

    @Test func aDearerBookNeedsAllItsCredits() {
        #expect(proState(books: 4).kind == .hasCredits(booksLeft: 4))
        #expect(proState(books: 3).kind == .needsCredits(newBook: nil))
        #expect(proState(books: 3).cost == .init(price: .customSize, paid: 0, needed: 4, booksLeft: 3))
        #expect(proState(books: 1, paid: 3, needed: 1).kind == .hasCredits(booksLeft: 1))
    }

    @Test func lifetimeSeesThePacksForADearerBook() {
        #expect(proState(books: 0, unlimited: .lifetime).kind == .needsCredits(newBook: nil))
        #expect(proState(books: 0, unlimited: .lifetime).cost.hasLifetime)
        #expect(proState(books: 4, unlimited: .lifetime).kind == .hasCredits(booksLeft: 4))
    }
}
