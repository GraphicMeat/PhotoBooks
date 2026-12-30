import CoreGraphics
import Credits
import Foundation
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import StoreKit
import Synchronization
import Testing
@testable import ExportFeature

/// A clock the test moves by hand. 16 Dec 2026, 18:40 UTC.
private final class TestClock: Sendable {
    private let date = Mutex(Date(timeIntervalSince1970: 1_797_446_400))
    var now: Date { date.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

private let britishEnglish = Locale(identifier: "en_GB")
private let utc = TimeZone(identifier: "UTC")!

/// The App Store purchase password prompt was cancelled.
private struct CancellingStorefront: Credits.Storefront {
    let fake: FakeStorefront
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { try await fake.offers() }
    func obtainWallet() async throws -> WalletGrant { try await fake.obtainWallet() }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult { try await fake.buy(pack, wallet: wallet) }
    func restoreWallet() async throws -> WalletGrant { throw StoreKitError.userCancelled }
}

/// Purchases wait on the fake's `offers` call, so a test can pause them.
private struct WaitingStorefront: Credits.Storefront {
    let fake: FakeStorefront
    var kind: StoreKind { .appStore }
    func offers() async throws -> [PackOffer] { [] }
    func obtainWallet() async throws -> WalletGrant { try await fake.obtainWallet() }
    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        _ = try await fake.server.offers()
        return try await fake.buy(pack, wallet: wallet)
    }
}

/// A fake server shared by every device of a test, in-memory wallets and
/// temporary folders. Never the network or the Keychain.
@MainActor
private final class Harness {
    let clock = TestClock()
    let server: FakeCreditsServer
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileTests-\(UUID().uuidString)")

    init() {
        let clock = clock
        server = FakeCreditsServer(now: { clock.now })
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A device with its own wallet holding `books` credits. Sideload with
    /// nil books: no wallet yet.
    func credits(_ kind: StoreKind, books: Int?, storefront: (any Credits.Storefront)? = nil,
                 appTransaction: String = "fake-app-transaction") async throws -> CreditsAccount {
        let wallets = InMemoryWalletStore()
        let folder = root.appendingPathComponent(UUID().uuidString)
        if kind == .direct, let books {
            let grant = try await server.createWallet()
            try wallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment))
            for _ in 0..<books { await server.credit(.books1, walletID: grant.walletID) }
        }
        let clock = clock
        let account = CreditsAccount(
            api: server,
            storefront: storefront ?? FakeStorefront(server: server, kind: kind, appTransaction: appTransaction),
            wallets: wallets,
            archive: UnlockArchive(directory: folder.appendingPathComponent("archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: folder.appendingPathComponent("state"), now: { clock.now })
        await account.refresh()
        if kind == .appStore, let books, books > 0, let id = account.account?.walletID {
            for _ in 0..<books { await server.credit(.books1, walletID: id) }
            await account.refresh()
        }
        return account
    }

    func model(_ credits: CreditsAccount, _ kind: StoreKind, book: ExportModel? = nil,
               second: @escaping @MainActor () async -> Void = { await Task.yield() }) -> ProfileModel {
        let clock = clock
        return ProfileModel(credits: credits, book: book, storeKind: kind, now: { clock.now }, second: second)
    }
}

@MainActor
private func page(_ model: ProfileModel) -> ProfilePage {
    model.page(locale: britishEnglish, timeZone: utc)
}

/// The pure page with everything quiet, for one changed input at a time.
private func make(account: Account? = nil, updatedAt: Date? = nil, isUnreachable: Bool = false,
                  refreshing: Bool = false, refreshError: CreditsError? = nil, paymentPending: Bool = false,
                  paymentProblem: Bool = false, isBuyingElsewhere: Bool = false, storeKind: StoreKind = .appStore,
                  book: ProfileBook? = nil, call: ProfileCall? = nil, panel: ProfilePanel? = nil,
                  now: Date = Date(timeIntervalSince1970: 1_797_446_400)) -> ProfilePage {
    ProfilePage.make(account: account, updatedAt: updatedAt, isUnreachable: isUnreachable, refreshing: refreshing,
                     refreshError: refreshError, paymentPending: paymentPending, paymentProblem: paymentProblem,
                     isBuyingElsewhere: isBuyingElsewhere, storeKind: storeKind, book: book, call: call,
                     panel: panel, locale: britishEnglish, timeZone: utc, now: now)
}

private func account(books: Int = 3, unlimited: Account.Unlimited? = nil,
                     history: [Account.HistoryEntry] = []) -> Account {
    Account(walletID: "w", environment: .production, booksLeft: books, unlimited: unlimited, pass: nil, history: history)
}

private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<500 where !(await MainActor.run { condition() }) {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(await MainActor.run { condition() })
}

/// Tests here hold calls on the fake server: a broken rule fails within the
/// limit (and the fake's own `holdLimit`) instead of hanging the run.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ProfileTests {
    // MARK: - Header and buying

    @Test func booksLeftAndBuyMore() {
        let shown = make(account: account(books: 3))
        #expect(shown.header == .books(3))
        #expect(shown.buyMore == ProfileActionState(action: .buyMore))
    }

    @Test func lifetimeShowsUnlimitedAndNoBuyMore() {
        for unlimited in [Account.Unlimited.lifetime, .donor] {
            let shown = make(account: account(books: 2, unlimited: unlimited))
            #expect(shown.header == .unlimited)
            #expect(shown.buyMore == nil)
        }
    }

    @Test func noBalanceYet() {
        #expect(make(refreshing: true).header == .unknown)
        #expect(make(isUnreachable: true).header == .unknown)
        // The sideload build before its first purchase.
        #expect(make(storeKind: .direct).header == .books(0))
    }

    @Test func buyingFollowsTheBookStepsRules() {
        let a = account(books: 0)
        #expect(make(account: a, paymentPending: true).buyMore?.enabled == false)
        #expect(make(account: a, paymentPending: true).paymentNote == .onItsWay)
        #expect(make(account: a, paymentProblem: true).buyMore?.enabled == false)
        #expect(make(account: a, paymentProblem: true).paymentNote == .problem)
        #expect(make(account: a, isBuyingElsewhere: true).buyMore?.enabled == false)
        #expect(make(account: a, isUnreachable: true).buyMore?.enabled == false)
        #expect(make(account: a, refreshError: .server("unauthorized"), storeKind: .direct).buyMore?.enabled == false)
        #expect(make(account: a, call: .buy(.books3), panel: .packs).buyMore
                == ProfileActionState(action: .buyMore, enabled: false, running: true, isOpen: true))
    }

    @Test func noPackListWhileAPaymentIsShownOrBuyingCannotWork() {
        let a = account(books: 0)
        #expect(make(account: a, panel: .packs).panel == .packs)
        #expect(make(account: a, paymentPending: true, panel: .packs).panel == nil)
        #expect(make(account: a, paymentProblem: true, panel: .packs).panel == nil)
        #expect(make(account: a, isUnreachable: true, panel: .packs).panel == nil)
        #expect(make(account: account(unlimited: .lifetime), panel: .packs).panel == nil)
        #expect(make(account: a, refreshError: .server("unauthorized"), storeKind: .direct, panel: .packs).panel == nil)
        #expect(make(account: a, isUnreachable: true, storeKind: .direct, panel: .recoveryCode).panel == .recoveryCode)
    }

    @Test func anAppStorePurchaseClosesThePackList() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let model = h.model(credits, .appStore)
        await model.toggle(.packs)
        #expect(model.panel == .packs)
        guard case .loaded(let offers) = model.purchases.offers else {
            Issue.record("prices did not load")
            return
        }
        #expect(offers.map(\.pack) == [.books1, .books3, .books10, .lifetime])

        await model.buy(.books3)
        #expect(page(model).header == .books(4))
        #expect(model.panel == nil)
    }

    @Test func theSideloadPurchaseShowsTheOpenedPage() async throws {
        let h = Harness()
        let credits = try await h.credits(.direct, books: 0)
        let model = h.model(credits, .direct)
        await model.toggle(.packs)
        await model.buy(.books3)
        #expect(model.panel == .packs)
        #expect(model.purchases.showsOpenedPage(account: credits.account))
    }

    // MARK: - Offline

    @Test func offlineKeepsTheLastNumberAndItsDate() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 3)
        h.clock.advance(3600)
        await h.server.setOffline(true)
        let model = h.model(credits, .appStore)
        await model.appear()

        let shown = page(model)
        #expect(shown.header == .books(3))
        // The date and time as the user's locale writes them.
        #expect(shown.offline == "Offline. Updated 16 Dec at 18:40.")
        #expect(make(account: account(), isUnreachable: true).offline == "Offline.")
        #expect(make(account: account()).offline == nil)
    }

    @Test func openingThePageRefreshes() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        await h.server.credit(.books3, walletID: try #require(credits.account?.walletID))
        let model = h.model(credits, .appStore)
        await model.appear()
        #expect(page(model).header == .books(4))
    }

    // MARK: - This book

    @Test func thisBookOnlyWithABookOpen() {
        #expect(make(account: account()).thisBook == nil)
        #expect(make(book: ProfileBook(entitlement: .unlimited, placed: 48)).thisBook == "Covered by lifetime.")
        #expect(make(book: ProfileBook(entitlement: .unlocked(newPhotos: 12), placed: 48)).thisBook
                == "Paid. 12 of 48 photos are new. Free to export until more than half are new.")
        #expect(make(book: ProfileBook(entitlement: .locked(newPhotos: 30, placed: 48, wasPaid: true), placed: 48)).thisBook
                == "30 of 48 photos are new since you paid for this book.")
        #expect(make(book: ProfileBook(entitlement: .locked(newPhotos: 48, placed: 48, wasPaid: false), placed: 48)).thisBook
                == "Not paid yet.")
    }

    @Test func oneNewPhotoIsSingular() {
        #expect(make(book: ProfileBook(entitlement: .unlocked(newPhotos: 1), placed: 48)).thisBook
                == "Paid. 1 of 48 photos is new. Free to export until more than half are new.")
        #expect(make(book: ProfileBook(entitlement: .unlocked(newPhotos: 0), placed: 48)).thisBook
                == "Paid. 0 of 48 photos are new. Free to export until more than half are new.")
        #expect(make(book: ProfileBook(entitlement: .locked(newPhotos: 1, placed: 1, wasPaid: true), placed: 1)).thisBook
                == "1 of 1 photos is new since you paid for this book.")
    }

    /// The words beside the large number follow the plural rules, not
    /// `count == 1`: French writes 0 in the singular.
    @Test func balanceCaptionIsPluralForTheCount() {
        #expect(ProfileScreen.caption(books: 0) == "books left to export")
        #expect(ProfileScreen.caption(books: 1) == "book left to export")
        #expect(ProfileScreen.caption(books: 2) == "books left to export")
    }

    @Test func thisBookComesFromTheOpenBook() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let book = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: credits)
        let model = h.model(credits, .appStore, book: book)
        #expect(page(model).thisBook == "Not paid yet.")
    }

    // MARK: - History

    @Test func historyNewestFirstInTheUsersLocale() {
        let day: TimeInterval = 24 * 3600
        let now = Date(timeIntervalSince1970: 1_797_446_400)
        let entries: [Account.HistoryEntry] = [
            .init(at: now - 400 * day, type: .bought, pack: .books1, credits: 1),
            .init(at: now - 3 * day, type: .bought, pack: .books3, credits: 3),
            .init(at: now - 2 * day, type: .used, pack: nil, credits: 1),
            .init(at: now - day, type: .bought, pack: .lifetime, credits: 0),
            .init(at: now - 0.5 * day, type: .used, pack: nil, credits: 0),
            .init(at: now - 0.25 * day, type: .refunded, pack: .books3, credits: 3),
            .init(at: now - 0.2 * day, type: .bought, pack: .books10, credits: 10),
            .init(at: now - 0.1 * day, type: .refunded, pack: .lifetime, credits: 0)
        ]
        let rows = make(account: account(history: entries), now: now).history
        #expect(rows.map(\.text) == [
            "Refunded lifetime", "Bought 10 books", "Refunded 3 books", "Exported a book",
            "Bought lifetime", "Used 1 for a book", "Bought 3 books", "Bought 1 book"
        ])
        #expect(rows.first?.date == "16 Dec")
        // Another year shows its year.
        #expect(rows.last?.date == "11 Nov 2025")
        #expect(make(account: account(history: [])).history.isEmpty)
    }

    @Test func theCreditsOfOneBookAreOneLine() {
        let now = Date(timeIntervalSince1970: 1_797_446_400)
        let used = [0.0, 1, 2, 3, 600].map { Account.HistoryEntry(at: now - $0, type: .used, pack: nil, credits: 1) }
        #expect(make(account: account(history: used), now: now).history.map(\.text)
                == ["Used 4 for a book", "Used 1 for a book"])
    }

    @Test func aGrownBookShowsWhatIsStillNeeded() {
        let grown = BookEntitlement.locked(newPhotos: 0, placed: 48, wasPaid: false, creditsPaid: 1, creditsNeeded: 3)
        #expect(make(book: ProfileBook(entitlement: grown, placed: 48)).thisBook == "Already paid: 1. Still needed: 3.")
    }

    @Test func anEntryOfAnUnknownKindIsSkipped() throws {
        let json = """
        {"walletID":"w","environment":"production","booksLeft":2,"unlimited":null,"pass":null,"history":[
          {"at":"2026-12-15T10:00:00Z","type":"bought","pack":"books3","credits":3},
          {"at":"2026-12-16T10:00:00Z","type":"gift","pack":"books3","credits":3},
          {"at":"2026-12-16T11:00:00Z","type":"used","pack":"poster","credits":1},
          {"at":"2026-12-16T12:00:00Z","type":"used","pack":null,"credits":1}
        ]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Account.self, from: Data(json.utf8))
        #expect(make(account: decoded).history.map(\.text) == ["Used 1 for a book", "Bought 3 books"])
    }

    // MARK: - Which actions each build has

    /// App Store rule: the App Store build never shows or takes a code, in
    /// any state. Its purchases belong to the Apple account alone.
    @Test func theAppStoreBuildNeverOffersCodeEntry() async throws {
        let codeEntry: Set<ProfileAction> = [.enterRecoveryCode, .emailRecoveryCode]
        let errors: [CreditsError?] = [nil, .unreachable, .server("unauthorized"), .server("not_verified")]
        let calls: [ProfileCall?] = [nil, .restore, .buy(.books1)]
        let panels: [ProfilePanel?] = [nil, .packs]
        for error in errors {
            for call in calls {
                for panel in panels {
                    for unlimited in [nil, Account.Unlimited.lifetime] {
                        let shown = make(account: account(unlimited: unlimited), isUnreachable: error == .unreachable,
                                         refreshError: error, call: call, panel: panel)
                        #expect(shown.footer.map(\.action) == [.restore])
                        #expect(codeEntry.isDisjoint(with: shown.footer.map(\.action)))
                    }
                }
            }
        }
        #expect(ProfileModel.panels(.appStore) == [.packs])

        // A refused wallet never opens a code field, and asking for one does nothing.
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let model = h.model(credits, .appStore)
        await model.appear()
        for panel in [ProfilePanel.recoveryCode, .resendCode] {
            await model.toggle(panel)
            #expect(model.panel == nil)
        }
        model.recoveryCodeText = "CODE"
        model.emailText = "a@b.c"
        await model.useRecoveryCode()
        await model.sendRecoveryEmail()
        let requests = await h.server.requests
        #expect(!requests.contains(.recoverWallet))
        #expect(!requests.contains(.resendRecoveryCode))
    }

    @Test func theSideloadBuildHasTheRecoveryCodeActions() {
        let shown = make(account: account(), storeKind: .direct)
        #expect(shown.footer.map(\.action) == [.enterRecoveryCode, .emailRecoveryCode])
        #expect(shown.footer.allSatisfy { $0.enabled && !$0.running })
    }

    // MARK: - While a call runs

    @Test func everyActionWaitsWhileARecoveryRuns() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 1)
        let model = h.model(direct, .direct)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: try #require(direct.account?.walletID))
        #expect(model.submit == ProfileActionState(action: .submit))

        await h.server.pause(.recoverWallet)
        let recovering = Task { await model.useRecoveryCode() }
        try await waitUntil { model.call == .recover }
        let shown = page(model)
        #expect(shown.footer == [
            ProfileActionState(action: .enterRecoveryCode, enabled: false, running: true, isOpen: true),
            ProfileActionState(action: .emailRecoveryCode, enabled: false)
        ])
        #expect(shown.buyMore?.enabled == false)
        #expect(model.submit == ProfileActionState(action: .submit, enabled: false, running: true))
        // Nothing else starts meanwhile.
        await model.toggle(.resendCode)
        #expect(model.panel == .recoveryCode)

        await h.server.resume(.recoverWallet)
        await recovering.value
        #expect(page(model).footer.allSatisfy { $0.enabled && !$0.running })
        #expect(page(model).buyMore?.enabled == true)
    }

    @Test func everyActionWaitsWhileARestoreRuns() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let model = h.model(credits, .appStore)
        await h.server.pause(.appleWallet)
        let restoring = Task { await model.restore() }
        try await waitUntil { model.call == .restore }
        #expect(page(model).footer == [
            ProfileActionState(action: .restore, enabled: false, running: true)
        ])
        #expect(page(model).buyMore?.enabled == false)
        await h.server.resume(.appleWallet)
        await restoring.value
        #expect(model.notice?.text == "Purchases restored.")
        #expect(page(model).footer.allSatisfy { $0.enabled })
    }

    @Test func aCancelledRestoreSaysNothing() async throws {
        let h = Harness()
        let front = CancellingStorefront(fake: FakeStorefront(server: h.server, kind: .appStore))
        let credits = try await h.credits(.appStore, books: 1, storefront: front)
        let model = h.model(credits, .appStore)
        await model.restore()
        #expect(model.notice == nil)
        #expect(model.call == nil)
    }

    @Test func aFailedRestoreSaysSo() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let model = h.model(credits, .appStore)
        await h.server.fail(.appleWallet, .before(.unreachable))
        await model.restore()
        #expect(model.notice?.text == "Can’t connect. Try again in a moment.")
        #expect(page(model).header == .books(1))
    }

    /// The step under the sheet shows the recovered balance at once.
    @Test func theBookStepShowsTheNewBalanceAfterThePageCloses() async throws {
        let h = Harness()
        let paid = try await h.server.createWallet()
        await h.server.credit(.books3, walletID: paid.walletID)
        let direct = try await h.credits(.direct, books: 0)
        let export = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: direct)
        export.begin()
        export.continueFromPreflight()
        let step = BookStepController(services: .live(model: export, credits: direct))
        #expect(BookStepState.current(model: export, credits: direct, storeKind: .direct, controller: step).kind
                == .needsCredits(newBook: nil))

        let model = h.model(direct, .direct, book: export)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: paid.walletID)
        await model.useRecoveryCode()
        #expect(BookStepState.current(model: export, credits: direct, storeKind: .direct, controller: step).kind
                == .hasCredits(booksLeft: 3))
    }

    // MARK: - Recovery code (sideload build)

    @Test func theRecoveryCodeOpensFirstWhenTheServerRefusesThisMac() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let walletID = try #require(direct.account?.walletID)
        await h.server.revokeSecrets(walletID: walletID)
        let model = h.model(direct, .direct)
        await model.appear()
        #expect(model.panel == .recoveryCode)
        #expect(page(model).footer.first == ProfileActionState(action: .enterRecoveryCode, isOpen: true))

        // Already refused when the page opens.
        let again = h.model(direct, .direct)
        await again.appear()
        #expect(again.panel == .recoveryCode)

        model.recoveryCodeText = await h.server.recoveryCode(walletID: walletID)
        await model.useRecoveryCode()
        #expect(model.notice?.text == "Your books are back on this Mac.")
        #expect(direct.refreshError == nil)
        #expect(page(model).header == .books(2))
    }

    @Test func aWrongRecoveryCodeChangesNothing() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let model = h.model(direct, .direct)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = "nope"
        await model.useRecoveryCode()
        #expect(model.notice?.text == "This code doesn’t work. Check it and try again.")
        #expect(page(model).header == .books(2))
        #expect(model.recoveryCodeText == "nope")
    }

    @Test func thisMacsOwnBooksAreNeverLeftSilently() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let other = try await h.server.createWallet()
        await h.server.credit(.books10, walletID: other.walletID)
        let code = await h.server.recoveryCode(walletID: other.walletID)
        let model = h.model(direct, .direct)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = code

        await model.useRecoveryCode()
        #expect(model.ownBalanceText
                == "This Mac has 2 books of its own. To get them back later, you need the recovery code from their purchase email.")
        #expect(page(model).header == .books(2))
        #expect(model.notice == nil)

        model.cancelRecovery()
        #expect(model.ownBalanceText == nil)
        #expect(page(model).header == .books(2))

        await model.useRecoveryCode()
        await model.confirmRecovery()
        #expect(model.ownBalanceText == nil)
        #expect(page(model).header == .books(10))
        #expect(model.notice?.text == "Your books are back on this Mac.")
        // The grant of the first call, never a second one.
        #expect(await h.server.count(.recoverWallet) == 2)
    }

    @Test func lifetimeAndAnUnknownBalanceGetTheirOwnWords() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 0)
        await h.server.setUnlimited(.lifetime, walletID: try #require(direct.account?.walletID))
        await direct.refresh()
        let other = try await h.server.createWallet()
        let model = h.model(direct, .direct)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await model.useRecoveryCode()
        #expect(model.ownBalanceText
                == "This Mac has lifetime of its own. To get it back later, you need the recovery code from its purchase email.")

        // A website checkout opened and not counted: maybe books of its own.
        let open = try await h.credits(.direct, books: 0)
        _ = try await open.buy(.books3)
        let asking = h.model(open, .direct)
        await asking.toggle(.recoveryCode)
        asking.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await asking.useRecoveryCode()
        #expect(asking.ownBalanceText
                == "This Mac may have books of its own. To get them back later, you need the recovery code from their purchase email.")
    }

    @Test func oneBookIsIt() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 1)
        let other = try await h.server.createWallet()
        let model = h.model(direct, .direct)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await model.useRecoveryCode()
        #expect(model.ownBalanceText
                == "This Mac has 1 book of its own. To get it back later, you need the recovery code from its purchase email.")
    }

    /// Agreed while a credit is being used: refused, and the question stays.
    @Test func aBusyConfirmationKeepsTheQuestion() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let export = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: direct)
        let other = try await h.server.createWallet()
        let model = h.model(direct, .direct, book: export)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await model.useRecoveryCode()
        let question = try #require(model.ownBalanceText)

        await h.server.pause(.unlock)
        let unlocking = Task { await export.useCredit(undoManager: nil) }
        try await waitUntil { direct.isUnlocking }
        await model.confirmRecovery()
        #expect(model.ownBalanceText == question)
        #expect(model.notice == nil)
        #expect(page(model).header == .books(2))
        await h.server.resume(.unlock)
        await unlocking.value
    }

    /// After switching to another wallet the book step shows the new
    /// balance, not an unfinished unlock that would spend its credit.
    @Test func afterASwitchTheBookStepShowsTheNewBalance() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let export = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: direct)
        export.begin()
        export.continueFromPreflight()
        let step = BookStepController(services: .live(model: export, credits: direct))
        await h.server.fail(.unlock, .after(.unreachable))
        await step.useCredit(undoManager: nil, storeKind: .direct)
        // A newer reply hides the step's "can't connect" line.
        h.clock.advance(1)
        await direct.refresh()
        #expect(BookStepState.current(model: export, credits: direct, storeKind: .direct, controller: step).kind
                == .unfinishedUnlock)

        let other = try await h.server.createWallet()
        await h.server.credit(.books3, walletID: other.walletID)
        let model = h.model(direct, .direct, book: export)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await model.useRecoveryCode()
        #expect(model.ownBalanceText?.hasPrefix("This Mac may have books") == true)
        await model.confirmRecovery()
        #expect(model.notice?.text == "Your books are back on this Mac.")
        #expect(BookStepState.current(model: export, credits: direct, storeKind: .direct, controller: step).kind
                == .hasCredits(booksLeft: 3))
    }

    /// The question goes away with the code it was asked for.
    @Test func theQuestionIsDroppedWithItsCode() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 2)
        let other = try await h.server.createWallet()
        let code = await h.server.recoveryCode(walletID: other.walletID)
        let model = h.model(direct, .direct)

        func ask() async {
            if model.panel != .recoveryCode { await model.toggle(.recoveryCode) }
            model.recoveryCodeText = code
            await model.useRecoveryCode()
            #expect(model.ownBalanceText != nil)
        }
        await ask()
        model.recoveryCodeText = code + " "
        #expect(model.ownBalanceText == nil)
        await model.confirmRecovery()
        #expect(page(model).header == .books(2))

        await ask()
        await model.toggle(.recoveryCode)
        #expect(model.ownBalanceText == nil)

        await ask()
        model.disappear()
        #expect(model.ownBalanceText == nil)
        await model.confirmRecovery()
        #expect(page(model).header == .books(2))
    }

    // MARK: - One wallet call in the whole app

    @Test func aPageOpenedAgainDuringARecoveryWaits() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 1)
        let code = await h.server.recoveryCode(walletID: try #require(direct.account?.walletID))
        let first = h.model(direct, .direct)
        await first.toggle(.recoveryCode)
        first.recoveryCodeText = code
        await h.server.pause(.recoverWallet)
        let recovering = Task { await first.useRecoveryCode() }
        try await waitUntil { direct.isChangingWallet }

        // The page closed and opened again: a new model on the same account.
        let again = h.model(direct, .direct)
        #expect(page(again).buyMore?.enabled == false)
        await again.toggle(.recoveryCode)
        again.recoveryCodeText = code
        #expect(again.submit?.enabled == false)
        await again.useRecoveryCode()
        #expect(again.notice == nil)
        #expect(await h.server.count(.recoverWallet) == 1)

        await h.server.resume(.recoverWallet)
        await recovering.value
        #expect(again.submit?.enabled == true)
        #expect(page(again).buyMore?.enabled == true)
    }

    @Test func twoPagesRestoreOnce() async throws {
        let h = Harness()
        let credits = try await h.credits(.appStore, books: 1)
        let one = h.model(credits, .appStore)
        let two = h.model(credits, .appStore)
        await h.server.pause(.appleWallet)
        let restoring = Task { await one.restore() }
        try await waitUntil { credits.isChangingWallet }
        let wallets = await h.server.count(.appleWallet)
        #expect(page(two).action(.restore)?.enabled == false)
        #expect(page(two).buyMore?.enabled == false)
        await two.restore()
        #expect(two.notice == nil)
        #expect(await h.server.count(.appleWallet) == wallets)
        await h.server.resume(.appleWallet)
        await restoring.value
        #expect(page(two).action(.restore)?.enabled == true)
    }

    @Test func noRestoreWhileTheBookStepBuys() async throws {
        let h = Harness()
        let front = WaitingStorefront(fake: FakeStorefront(server: h.server, kind: .appStore))
        let credits = try await h.credits(.appStore, books: 0, storefront: front)
        let model = h.model(credits, .appStore)
        await h.server.pause(.offers)
        let buying = Task { try await credits.buy(.books1) }
        try await waitUntil { credits.isBuying }
        #expect(page(model).action(.restore)?.enabled == false)
        let wallets = await h.server.count(.appleWallet)
        await model.restore()
        #expect(model.notice == nil)
        #expect(await h.server.count(.appleWallet) == wallets)
        await h.server.resume(.offers)
        _ = try await buying.value
        #expect(page(model).action(.restore)?.enabled == true)
    }

    @Test func noRecoveryWhileTheBookStepUsesACredit() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 1)
        let export = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: direct)
        let other = try await h.server.createWallet()
        let model = h.model(direct, .direct, book: export)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: other.walletID)
        await h.server.pause(.unlock)
        let unlocking = Task { await export.useCredit(undoManager: nil) }
        try await waitUntil { direct.isUnlocking }
        #expect(model.submit?.enabled == false)
        await model.useRecoveryCode()
        #expect(model.notice == nil)
        #expect(await h.server.count(.recoverWallet) == 0)
        await h.server.resume(.unlock)
        await unlocking.value
        #expect(model.submit?.enabled == true)
    }

    @Test func noCreditIsUsedWhileARecoveryRuns() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: 1)
        let export = ExportModel(document: BookDocument(book: Self.book(photos: 6)), imageStore: NoImages(), credits: direct)
        export.begin()
        export.continueFromPreflight()
        let step = BookStepController(services: .live(model: export, credits: direct))
        let model = h.model(direct, .direct, book: export)
        await model.toggle(.recoveryCode)
        model.recoveryCodeText = await h.server.recoveryCode(walletID: try #require(direct.account?.walletID))
        await h.server.pause(.recoverWallet)
        let recovering = Task { await model.useRecoveryCode() }
        try await waitUntil { direct.isChangingWallet }

        let state = BookStepState.current(model: export, credits: direct, storeKind: .direct, controller: step)
        let footer = BookStepFooter.make(state: state, busy: step.busy, isUsingCredit: export.isUsingCredit,
                                         isBuyingElsewhere: false, walletChanging: direct.isChangingWallet,
                                         canOpenProfile: true)
        #expect(footer.buttons.first { $0.role == .useCredit }?.enabled == false)
        #expect(footer.buyEnabled == false)
        // Pressed anyway (a key, a second window): nothing is sent, nothing is shown.
        await step.useCredit(undoManager: nil, storeKind: .direct)
        #expect(export.bookStepError == nil)
        #expect(step.visibleFailure(updatedAt: direct.updatedAt, callRunning: false) == nil)
        await step.buy(.books1)
        #expect(step.visibleFailure(updatedAt: direct.updatedAt, callRunning: false) == nil)
        #expect(await h.server.count(.unlock) == 0)
        #expect(await h.server.count(.checkout) == 0)

        await h.server.resume(.recoverWallet)
        await recovering.value
    }

    // MARK: - New recovery code (sideload build)

    @Test func theSameAnswerForAKnownAndAnUnknownAddress() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: nil)
        let model = h.model(direct, .direct)
        await model.toggle(.resendCode)
        #expect(model.submit?.enabled == false)

        model.emailText = "buyer@example.com"
        await model.sendRecoveryEmail()
        let known = model.notice
        try await waitUntil { model.resendWait == 0 }
        model.emailText = "stranger@example.com"
        await model.sendRecoveryEmail()
        #expect(model.notice == known)
        #expect(known?.text == "If we know this address, a new code is on its way.")
        #expect(await h.server.count(.resendRecoveryCode) == 2)
    }

    /// Seconds that pass only when the test says so.
    @MainActor private final class Seconds {
        var ready = 0
        func pass() async {
            while ready == 0 { try? await Task.sleep(for: .milliseconds(1)) }
            ready -= 1
        }
    }

    @Test func sendWaitsThirtySecondsAfterACodeWasSent() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: nil)
        let seconds = Seconds()
        let model = h.model(direct, .direct, second: { await seconds.pass() })
        await model.toggle(.resendCode)
        model.emailText = "buyer@example.com"
        await model.sendRecoveryEmail()
        #expect(model.resendWait == 30)
        #expect(model.submit?.enabled == false)

        // Neither the button nor Return sends during the pause.
        await model.sendRecoveryEmail()
        #expect(await h.server.count(.resendRecoveryCode) == 1)
        seconds.ready = 29
        try await waitUntil { model.resendWait == 1 }
        #expect(model.submit?.enabled == false)
        seconds.ready = 1
        try await waitUntil { model.resendWait == 0 }
        #expect(model.submit?.enabled == true)
    }

    @Test func aFailedSendCanBeTriedAgainAtOnce() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: nil)
        let model = h.model(direct, .direct)
        await model.toggle(.resendCode)
        model.emailText = "buyer@example.com"
        await h.server.fail(.resendRecoveryCode, .before(.server("bad_request")))
        await model.sendRecoveryEmail()
        #expect(model.resendWait == 0)
        #expect(model.submit?.enabled == true)
    }

    @Test func theServersLimitsGetAShortLine() async throws {
        let h = Harness()
        let direct = try await h.credits(.direct, books: nil)
        let model = h.model(direct, .direct)
        await model.toggle(.resendCode)
        model.emailText = "buyer@example.com"
        await h.server.fail(.resendRecoveryCode, .before(.server("rate_limited")))
        await model.sendRecoveryEmail()
        #expect(model.notice?.text == "Too many tries. Try again later.")
        await h.server.fail(.resendRecoveryCode, .before(.server("bad_request")))
        await model.sendRecoveryEmail()
        #expect(model.notice?.text == "Check the email address.")
    }

    @Test func anAddressNeedsAnAtSign() {
        #expect(ProfileModel.looksLikeEmail(" a@b.c "))
        #expect(!ProfileModel.looksLikeEmail("ab.c"))
        #expect(!ProfileModel.looksLikeEmail("@b.c"))
        #expect(!ProfileModel.looksLikeEmail("a@"))
        #expect(!ProfileModel.looksLikeEmail("a b@c.d"))
    }

    // MARK: - A book

    private struct NoImages: ImageStore {
        struct Missing: Error {}
        func thumbnail(for id: PhotoID, maxPixelSize: Int) async throws -> CGImage { throw Missing() }
        func fullImage(for id: PhotoID) async throws -> CGImage { throw Missing() }
    }

    private static func book(photos: Int) -> Book {
        let preset = PresetLibrary.preset(id: "blurb-small-square")!
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.pages = [Page(role: .cover, origin: .template(id: "cover-hero"))]
        book.pages += (0..<20).map { _ in Page(role: .standard, origin: .template(id: "hero-inset")) }
        for index in 0..<photos {
            let id = PhotoID(rawValue: "p\(index)")
            book.photoLibrary.append(PhotoRef(
                id: id, source: .photoKit(localIdentifier: id.rawValue), pixelWidth: 6000, pixelHeight: 4000,
                captureDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))))
            book.pages[1 + index % 20].photoSlots.append(
                PhotoSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), photoID: id))
        }
        return book
    }
}
