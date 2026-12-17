import CoreGraphics
import Credits
import Foundation
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import StoreKit
import Testing
@testable import ExportFeature

/// Every photo is the same small gray image.
private struct GrayPhotosStore: ImageStore {
    struct NoImage: Error {}

    func thumbnail(for id: PhotoID, maxPixelSize: Int) async throws -> CGImage { try Self.image() }
    func fullImage(for id: PhotoID) async throws -> CGImage { try Self.image() }

    static func image() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw NoImage() }
        return image
    }
}

/// A fake credits server, an in-memory wallet and temporary folders. Never
/// the network or the Keychain.
@MainActor
private final class Harness {
    let server = FakeCreditsServer()
    let wallets = InMemoryWalletStore()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("BookStepFlow-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: root) }

    func account(books: Int, kind: StoreKind = .appStore) async throws -> CreditsAccount {
        let account = CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: kind), wallets: wallets,
            archive: UnlockArchive(directory: root.appendingPathComponent("archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("state"))
        await account.refresh()
        // The sideload build gets its wallet with the first purchase.
        if kind == .direct { _ = try await account.buy(.books1) }
        await account.refresh()
        let walletID = try #require(account.account?.walletID)
        for _ in 0..<books { await server.credit(.books1, walletID: walletID) }
        await account.refresh()
        return account
    }

    func booksLeft() async throws -> Int? {
        await server.booksLeft(walletID: try #require(try wallets.wallet(in: .production)).walletID)
    }
}

/// Waits for a call to start.
@MainActor
private final class Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var entered = 0

    func pass() async {
        entered += 1
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@MainActor
@Suite struct BookStepFlowTests {
    // MARK: - A real book, account and fake server

    private func book(photos: Int = 10) -> Book {
        let preset = PresetLibrary.preset(id: "blurb-small-square")!
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.pages = [Page(role: .cover, origin: .template(id: "cover-hero"))]
        book.pages += (0..<20).map { _ in Page(role: .standard, origin: .template(id: "hero-inset")) }
        place(photos, prefix: "p", height: 4000, in: &book)
        return book
    }

    private func place(_ count: Int, prefix: String, height: Int, in book: inout Book) {
        let standard = book.pages.indices.filter { book.pages[$0].role == .standard }
        let offset = book.photoLibrary.count
        for index in 0..<count {
            let id = PhotoID(rawValue: "\(prefix)\(index)")
            book.photoLibrary.append(PhotoRef(
                id: id, source: .photoKit(localIdentifier: id.rawValue), pixelWidth: 6000, pixelHeight: height,
                captureDate: Date(timeIntervalSince1970: 1_700_000_000 + Double((offset + index) * 60))))
            book.pages[standard[(offset + index) % standard.count]].photoSlots.append(
                PhotoSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), photoID: id))
        }
    }

    private func state(_ model: ExportModel, _ credits: CreditsAccount,
                       _ controller: BookStepController, storeKind: StoreKind = .appStore) -> BookStepState {
        BookStepState.current(model: model, credits: credits, storeKind: storeKind, controller: controller)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 where !(await condition()) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await condition())
    }

    /// Credits left, the credit call's reply is lost, the step says it
    /// cannot check the books. "Try again" refreshes and offers to finish
    /// the unlock, which then costs one credit in total.
    @Test func aLostReplyIsFinishedAfterTryAgainForOneCredit() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, controller).kind == .hasCredits(booksLeft: 2))

        await h.server.fail(.unlock, .after(.unreachable))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(model.bookStepError == .unreachable)
        #expect(state(model, credits, controller).kind == .unreachable)
        #expect(controller.busy == nil)

        await controller.tryAgain()
        #expect(controller.busy == nil)
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        #expect(try await h.booksLeft() == 1)

        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(state(model, credits, controller).kind == .justUnlocked(booksLeft: 1))
        #expect(try await h.booksLeft() == 1)
        #expect(await h.server.count(.unlock) == 2)
        #expect(Set(await h.server.unlockRequestIDs).count == 1)
    }

    /// Every photo is replaced while the credit call runs: the receipt pays
    /// for the old photos, and the step shows the book as locked again, with
    /// a working button.
    @Test func photosReplacedDuringTheCallShowTheLockedStateAgain() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2)
        let document = BookDocument(book: book())
        let model = ExportModel(document: document, imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        await h.server.pause(.unlock)
        let press = Task { await controller.useCredit(undoManager: nil, storeKind: .appStore) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        #expect(controller.busy == .credit)
        document.mutate({ book in
            book.photoLibrary = []
            for index in book.pages.indices { book.pages[index].photoSlots = [] }
            place(10, prefix: "q", height: 4500, in: &book)
        }, undoManager: nil)
        await h.server.resume(.unlock)
        await press.value

        #expect(controller.busy == nil)
        #expect(controller.failure == nil)
        // The book file now holds a receipt for the old photos: a new book, one credit left.
        #expect(state(model, credits, controller).kind
                == .newBook(BookStepState.NewPhotos(new: 10, placed: 10), booksLeft: 1))
        #expect(model.entitlement == .locked(newPhotos: 10, placed: 10, wasPaid: true))
    }

    /// Sideload: the server no longer accepts this Mac's wallet. Using a
    /// credit fails `unauthorized`, the account is read again, and the step
    /// asks for the recovery code at once. No credit is spent.
    @Test func anUnknownWalletAsksForTheRecoveryCodeInTheSideloadBuild() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2, kind: .direct)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, controller, storeKind: .direct).kind == .hasCredits(booksLeft: 2))

        await h.server.revokeSecrets(walletID: try #require(credits.account?.walletID))
        await controller.useCredit(undoManager: nil, storeKind: .direct)
        #expect(model.bookStepError == .server("unauthorized"))
        #expect(credits.refreshError == .server("unauthorized"))
        let shown = state(model, credits, controller, storeKind: .direct)
        #expect(shown.kind == .recoveryCodeNeeded)
        #expect(!shown.showsFailure)
        #expect(try await h.booksLeft() == 2)
    }

    @Test func noCreditsLeftRefreshesAndShowsThePacks() async throws {
        let h = Harness()
        let credits = try await h.account(books: 1)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        // The credit was used on another device since the last refresh.
        let other = try await h.server.unlock(requestID: UUID().uuidString, digest: String(repeating: "A", count: 43),
                                              secret: try #require(try h.wallets.wallet(in: .production)).secret)
        #expect(other.account.booksLeft == 0)
        #expect(state(model, credits, controller).kind == .hasCredits(booksLeft: 1))

        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(model.bookStepError == .server("no_credits"))
        #expect(state(model, credits, controller).kind == .needsCredits(newBook: nil))
        #expect(!state(model, credits, controller).showsFailure)
    }

    // MARK: - The controller alone

    private func services(useCredit: @escaping @MainActor () async -> CreditsError? = { nil },
                          refresh: @escaping @MainActor () async -> Void = {},
                          offers: @escaping @MainActor () async throws -> [PackOffer] = { [] },
                          buy: @escaping @MainActor (BookPack) async throws -> Bool = { _ in false },
                          account: @escaping @MainActor () -> Account? = { nil },
                          updatedAt: @escaping @MainActor () -> Date? = { nil }) -> BookStepController.Services {
        BookStepController.Services(useCredit: { _ in await useCredit() }, refresh: refresh, offers: offers, buy: buy,
                                    account: account, updatedAt: updatedAt)
    }

    @Test func aCreditCallDisablesEveryOtherCall() async {
        let gate = Gate()
        var calls = 0
        let controller = BookStepController(services: services(useCredit: {
            calls += 1
            await gate.pass()
            return nil
        }))
        let press = Task { await controller.useCredit(undoManager: nil, storeKind: .appStore) }
        while gate.entered == 0 { await Task.yield() }
        #expect(controller.busy == .credit)
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        await controller.buy(.books3)
        await controller.tryAgain()
        #expect(calls == 1)
        gate.open()
        await press.value
        #expect(controller.busy == nil)
    }

    @Test func tryAgainRefreshesWithProgressAndClearsTheFailure() async {
        let gate = Gate()
        var refreshes = 0
        let controller = BookStepController(services: services(useCredit: { .unreachable }, refresh: {
            refreshes += 1
            await gate.pass()
        }))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(controller.failure == .unreachable)
        let retry = Task { await controller.tryAgain() }
        while gate.entered == 0 { await Task.yield() }
        #expect(controller.busy == .refresh)
        #expect(controller.failure == nil)
        gate.open()
        await retry.value
        #expect(refreshes == 1)
        #expect(controller.busy == nil)
    }

    /// Sideload: an `unauthorized` credit call reads the account, which
    /// then shows the recovery-code state instead of a generic line.
    @Test func unauthorizedRefreshesInTheSideloadBuild() async {
        var refreshes = 0
        let controller = BookStepController(services: services(useCredit: { .server("unauthorized") },
                                                               refresh: { refreshes += 1 }))
        await controller.useCredit(undoManager: nil, storeKind: .direct)
        #expect(refreshes == 1)
        #expect(controller.failure == nil)
        #expect(controller.busy == nil)
    }

    /// App Store: the account already renewed its wallet once, so an
    /// `unauthorized` that still arrives keeps the generic line.
    @Test func unauthorizedShowsTheLineInTheAppStoreBuild() async {
        var refreshes = 0
        let controller = BookStepController(services: services(useCredit: { .server("unauthorized") },
                                                               refresh: { refreshes += 1 }))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(refreshes == 0)
        #expect(controller.failure == .other)
    }

    @Test(arguments: [CreditsError.server("local_error"), .server("not_verified"), .server("bad_request")])
    func otherCreditErrorsShowALine(_ error: CreditsError) async {
        let controller = BookStepController(services: services(useCredit: { error }))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(controller.failure == .other)
        #expect(controller.busy == nil)
    }

    @Test func tryAgainReloadsPacksThatFailed() async {
        var fail = true
        let offer = PackOffer(pack: .books1, price: 4, currencyCode: "EUR", displayPrice: "€4.00")
        let controller = BookStepController(services: services(offers: {
            if fail { throw CreditsError.unreachable }
            return [offer]
        }))
        await controller.loadOffers()
        #expect(controller.offers == .unavailable)
        fail = false
        await controller.tryAgain()
        #expect(controller.offers == .loaded([offer]))
    }

    @Test func noPacksAtAllAreUnavailable() async {
        let controller = BookStepController(services: services(offers: { [] }))
        await controller.loadOffers()
        #expect(controller.offers == .unavailable)
    }

    @Test func aCancelledPurchaseShowsNothing() async {
        let controller = BookStepController(services: services(buy: { _ in throw StoreKitError.userCancelled }))
        await controller.buy(.books3)
        #expect(controller.failure == nil)
        #expect(controller.busy == nil)
    }

    @Test func aStoreErrorKeepsTheScreenWithALine() async {
        let controller = BookStepController(services: services(buy: { _ in throw StoreKitError.networkError(URLError(.notConnectedToInternet)) }))
        await controller.buy(.books3)
        #expect(controller.failure == .other)
    }

    @Test func aPurchaseThatCannotReachTheServerLooksUnreachable() async {
        let controller = BookStepController(services: services(buy: { _ in throw CreditsError.unreachable }))
        await controller.buy(.books10)
        #expect(controller.failure == .unreachable)
    }

    @Test func aPurchaseShowsProgressOnItsPack() async {
        let gate = Gate()
        let controller = BookStepController(services: services(buy: { _ in await gate.pass(); return false }))
        let buying = Task { await controller.buy(.books10) }
        while gate.entered == 0 { await Task.yield() }
        #expect(controller.busy == .buy(.books10))
        gate.open()
        await buying.value
        #expect(controller.busy == nil)
    }

    // MARK: - A failure goes with a newer account reply

    @Test func aFailureGoesWhenANewerReplyArrives() async {
        var updatedAt: Date? = Date(timeIntervalSince1970: 1)
        let controller = BookStepController(services: services(useCredit: { .unreachable },
                                                               updatedAt: { updatedAt }))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(controller.visibleFailure(updatedAt: updatedAt, callRunning: false) == .unreachable)
        // The app became active and the account was read again.
        updatedAt = Date(timeIntervalSince1970: 2)
        #expect(controller.visibleFailure(updatedAt: updatedAt, callRunning: false) == nil)
        // Not while a credit call still runs.
        #expect(controller.visibleFailure(updatedAt: updatedAt, callRunning: true) == .unreachable)
    }

    @Test func theFailureLineGoesWhenANewerReplyArrives() async {
        var updatedAt: Date? = nil
        let controller = BookStepController(services: services(useCredit: { .server("local_error") },
                                                               updatedAt: { updatedAt }))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(controller.visibleFailure(updatedAt: nil, callRunning: false) == .other)
        updatedAt = Date(timeIntervalSince1970: 5)
        #expect(controller.visibleFailure(updatedAt: updatedAt, callRunning: false) == nil)
    }

    /// The whole path: the credit call is lost, then the account refreshes
    /// on its own (the app became active), and the step no longer says it
    /// cannot connect.
    @Test func aRefreshFromOutsideTheStepClearsUnreachable() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        await h.server.fail(.unlock, .before(.unreachable))
        await controller.useCredit(undoManager: nil, storeKind: .appStore)
        #expect(state(model, credits, controller).kind == .unreachable)
        try await Task.sleep(for: .milliseconds(5))
        await credits.refresh()
        let after = state(model, credits, controller)
        #expect(after.kind != .unreachable)
        #expect([.unfinishedUnlock, .hasCredits(booksLeft: 2)].contains(after.kind))
    }

    // MARK: - A credit call that outlives the flow

    @Test func aCreditCallStartedBeforeTheFlowClosedKeepsContinueDisabled() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let first = BookStepController(services: .live(model: model, credits: credits))
        await h.server.pause(.unlock)
        let press = Task { await first.useCredit(undoManager: nil, storeKind: .appStore) }
        try await waitUntil { await h.server.count(.unlock) == 1 }

        // Closed and opened again: a new step, a new controller.
        model.dismissFlow()
        model.begin()
        model.continueFromPreflight()
        let second = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, second).kind == .hasCredits(booksLeft: 2))
        let reopened = footer(model, credits, second)
        #expect(reopened.button(.continueWithSponsorPages)?.enabled == false)
        #expect(reopened.button(.useCredit)?.running == true)
        #expect(reopened.button(.useCredit)?.enabled == false)
        #expect(!reopened.buyEnabled)

        await h.server.resume(.unlock)
        await press.value
        #expect(state(model, credits, second).kind == .justUnlocked(booksLeft: 1))
        #expect(footer(model, credits, second).button(.continueExport)?.enabled == true)
        #expect(try await h.booksLeft() == 1)
        #expect(await h.server.count(.unlock) == 1)
    }

    // MARK: - The screen does not change because a credit call started

    /// An unlock whose reply was lost: the server spent the credit, the
    /// request stays pending. `books` is the balance before.
    private func lostReply(books: Int) async throws -> (Harness, CreditsAccount, ExportModel) {
        let h = Harness()
        let credits = try await h.account(books: books)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        await h.server.fail(.unlock, .after(.unreachable))
        await model.useCredit(undoManager: nil)
        await credits.refresh()
        #expect(model.hasPendingUnlock)
        return (h, credits, model)
    }

    /// Presses the step's credit button as the view does, with the unlock
    /// held on the server; returns the running press.
    private func press(_ controller: BookStepController, _ model: ExportModel, _ credits: CreditsAccount,
                       _ h: Harness) async throws -> Task<Void, Never> {
        let shown = state(model, credits, controller).kind
        let calls = await h.server.count(.unlock)
        await h.server.pause(.unlock)
        let task = Task { await controller.useCredit(undoManager: nil, storeKind: .appStore, shown: shown) }
        try await waitUntil { await h.server.count(.unlock) == calls + 1 }
        return task
    }

    @Test func anUnfinishedUnlockAtBalanceZeroKeepsItsScreenDuringItsOwnCall() async throws {
        let (h, credits, model) = try await lostReply(books: 1)
        let controller = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        let running = try await press(controller, model, credits, h)
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        #expect(footer(model, credits, controller).button(.finishUnlock)?.running == true)
        await h.server.resume(.unlock)
        await running.value
        #expect(state(model, credits, controller).kind == .justUnlocked(booksLeft: 0))
        #expect(try await h.booksLeft() == 0)
    }

    @Test func anUnfinishedUnlockWithCreditsLeftKeepsItsScreenDuringItsOwnCall() async throws {
        let (h, credits, model) = try await lostReply(books: 2)
        let controller = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        let running = try await press(controller, model, credits, h)
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        #expect(footer(model, credits, controller).button(.finishUnlock)?.running == true)
        await h.server.resume(.unlock)
        await running.value
        #expect(state(model, credits, controller).kind == .justUnlocked(booksLeft: 1))
        #expect(try await h.booksLeft() == 1)
    }

    @Test func aFirstCallFromHasCreditsKeepsItsScreen() async throws {
        let h = Harness()
        let credits = try await h.account(books: 2)
        let model = ExportModel(document: BookDocument(book: book()), imageStore: GrayPhotosStore(), credits: credits)
        model.begin()
        model.continueFromPreflight()
        let controller = BookStepController(services: .live(model: model, credits: credits))
        let running = try await press(controller, model, credits, h)
        #expect(state(model, credits, controller).kind == .hasCredits(booksLeft: 2))
        #expect(footer(model, credits, controller).button(.useCredit)?.running == true)
        await h.server.resume(.unlock)
        await running.value
        #expect(state(model, credits, controller).kind == .justUnlocked(booksLeft: 1))
    }

    /// Opened again while an earlier call runs, balance 0: the unfinished
    /// unlock with progress, but not "interrupted".
    @Test func reopeningAtBalanceZeroShowsTheRunningUnlock() async throws {
        let (h, credits, model) = try await lostReply(books: 1)
        let first = BookStepController(services: .live(model: model, credits: credits))
        let running = try await press(first, model, credits, h)
        model.dismissFlow()
        model.begin()
        model.continueFromPreflight()
        let second = BookStepController(services: .live(model: model, credits: credits))
        let shown = state(model, credits, second)
        #expect(shown.kind == .unfinishedUnlock)
        #expect(!shown.showsInterruptedNote)
        let footer = footer(model, credits, second)
        #expect(footer.button(.finishUnlock)?.running == true)
        #expect(footer.button(.continueWithSponsorPages)?.enabled == false)
        await h.server.resume(.unlock)
        await running.value
        #expect(state(model, credits, second).kind == .justUnlocked(booksLeft: 0))
    }

    /// Opened again while an earlier call runs, credits left: "Has
    /// credits" with progress.
    @Test func reopeningWithCreditsLeftShowsHasCreditsWithProgress() async throws {
        let (h, credits, model) = try await lostReply(books: 2)
        let first = BookStepController(services: .live(model: model, credits: credits))
        let running = try await press(first, model, credits, h)
        model.dismissFlow()
        model.begin()
        model.continueFromPreflight()
        let second = BookStepController(services: .live(model: model, credits: credits))
        #expect(state(model, credits, second).kind == .hasCredits(booksLeft: 1))
        #expect(footer(model, credits, second).button(.useCredit)?.running == true)
        await h.server.resume(.unlock)
        await running.value
        #expect(state(model, credits, second).kind == .justUnlocked(booksLeft: 1))
        #expect(try await h.booksLeft() == 1)
    }

    private func footer(_ model: ExportModel, _ credits: CreditsAccount,
                        _ controller: BookStepController) -> BookStepFooter {
        .make(state: state(model, credits, controller), busy: controller.busy, isUsingCredit: model.isUsingCredit,
              isBuyingElsewhere: false, canOpenProfile: false)
    }

    // MARK: - An opened payment page

    @Test func anOpenedPageIsShownUntilMoreCreditsArrive() async {
        var account = Self.account(booksLeft: 0)
        let controller = BookStepController(services: services(buy: { _ in true }, account: { account }))
        #expect(!controller.showsOpenedPage(account: account))
        await controller.buy(.books3)
        #expect(controller.showsOpenedPage(account: account))
        // A reply with the same balance keeps it.
        #expect(controller.showsOpenedPage(account: Self.account(booksLeft: 0)))
        account = Self.account(booksLeft: 3)
        #expect(!controller.showsOpenedPage(account: account))
    }

    @Test func anOpenedPageGoesWithLifetime() async {
        let controller = BookStepController(services: services(buy: { _ in true },
                                                               account: { Self.account(booksLeft: 0) }))
        await controller.buy(.lifetime)
        #expect(!controller.showsOpenedPage(account: Self.account(booksLeft: 0, unlimited: .lifetime)))
    }

    @Test func anotherPurchaseRemovesTheOpenedPageNote() async {
        let gate = Gate()
        var calls = 0
        let controller = BookStepController(services: services(buy: { _ in
            calls += 1
            if calls == 2 { await gate.pass() }
            return calls == 1
        }, account: { Self.account(booksLeft: 0) }))
        await controller.buy(.books3)
        #expect(controller.showsOpenedPage(account: Self.account(booksLeft: 0)))
        let second = Task { await controller.buy(.books10) }
        while gate.entered == 0 { await Task.yield() }
        #expect(!controller.showsOpenedPage(account: Self.account(booksLeft: 0)))
        gate.open()
        await second.value
        // The App Store opens no page.
        #expect(!controller.showsOpenedPage(account: Self.account(booksLeft: 0)))
    }

    @Test func anAppStorePurchaseShowsNoPageNote() async {
        let controller = BookStepController(services: services(buy: { _ in false }))
        await controller.buy(.books3)
        #expect(!controller.showsOpenedPage(account: nil))
    }

    private static func account(booksLeft: Int, unlimited: Account.Unlimited? = nil) -> Account {
        Account(walletID: "w", environment: .production, booksLeft: booksLeft, unlimited: unlimited,
                pass: nil, history: [])
    }

    @Test func theOwnerMakesTheControllerOnce() {
        let owner = BookStepControllerOwner()
        var made = 0
        let make = {
            made += 1
            return BookStepController(services: self.services())
        }
        let first = owner.controller(make)
        let second = owner.controller(make)
        #expect(first === second)
        #expect(made == 1)
    }
}

extension BookStepFooter {
    func button(_ role: Role) -> Button? { buttons.first { $0.role == role } }
}
