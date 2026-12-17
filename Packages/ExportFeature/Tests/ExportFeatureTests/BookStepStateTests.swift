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
                       offersUnavailable: Bool = false) -> BookStepState {
        BookStepState.make(entitlement: entitlement, account: books.map(account),
                           isUnreachable: isUnreachable, paymentPending: paymentPending, placed: placed,
                           hasPendingUnlock: hasPendingUnlock, paymentProblem: paymentProblem,
                           refreshError: refreshError, storeKind: storeKind, failure: failure,
                           offersUnavailable: offersUnavailable)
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

    @Test func noCreditsShowsThePacks() {
        #expect(state(books: 0).kind == .needsCredits(newBook: nil))
        #expect(state(books: nil).kind == .needsCredits(newBook: nil))
    }

    @Test func tooManyNewPhotosWithoutCreditsShowsThePacks() {
        #expect(state(Self.paidBefore, books: 0).kind
                == .needsCredits(newBook: BookStepState.NewPhotos(new: 30, placed: 48)))
    }

    @Test func packsThatCannotBeLoadedLookUnreachable() {
        #expect(state(books: 0, offersUnavailable: true).kind == .unreachable)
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

    @Test func creditsLeftComeBeforeTheRecoveryCode() {
        #expect(state(books: 1, refreshError: .server("unauthorized"), storeKind: .direct).kind
                == .hasCredits(booksLeft: 1))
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

    @Test func pricePerBookInEuros() {
        let locale = Locale(identifier: "de_DE")
        #expect(offer(.books3, Decimal(string: "9.99")!, "EUR").pricePerBook(locale: locale) == money("3.33", "EUR", locale))
        // 2.499 rounds down to the cent.
        #expect(offer(.books10, Decimal(string: "24.99")!, "EUR").pricePerBook(locale: locale) == money("2.49", "EUR", locale))
    }

    @Test func pricePerBookInDollars() {
        let locale = Locale(identifier: "en_US")
        #expect(offer(.books3, Decimal(string: "9.99")!, "USD").pricePerBook(locale: locale) == "$3.33")
        #expect(offer(.books10, Decimal(string: "24.99")!, "USD").pricePerBook(locale: locale) == "$2.49")
        // 3.3333 rounds down, never up to 3.34.
        #expect(offer(.books3, Decimal(string: "10.00")!, "USD").pricePerBook(locale: locale) == "$3.33")
    }

    @Test func pricePerBookWithoutDecimals() {
        let locale = Locale(identifier: "ja_JP")
        #expect(offer(.books3, 2000, "JPY").pricePerBook(locale: locale) == money("666", "JPY", locale))
        #expect(offer(.books10, 3999, "JPY").pricePerBook(locale: locale) == money("399", "JPY", locale))
        // A yen amount is never shown with decimals.
        #expect(offer(.books3, 1000, "JPY").pricePerBook(locale: locale)?.contains("333.") == false)
    }

    @Test func singleBooksAndLifetimeHaveNoPricePerBook() {
        #expect(offer(.books1, Decimal(string: "3.99")!, "EUR").pricePerBook(locale: Locale(identifier: "en_IE")) == nil)
        #expect(offer(.lifetime, Decimal(string: "99.99")!, "EUR").pricePerBook(locale: Locale(identifier: "en_IE")) == nil)
    }
}
