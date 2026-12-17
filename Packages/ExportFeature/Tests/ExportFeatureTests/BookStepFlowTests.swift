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

    func account(books: Int) async throws -> CreditsAccount {
        let account = CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: .appStore), wallets: wallets,
            archive: UnlockArchive(directory: root.appendingPathComponent("archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("state"))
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
                       _ controller: BookStepController) -> BookStepState {
        BookStepState.current(model: model, credits: credits, storeKind: .appStore, controller: controller)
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
        await controller.useCredit(undoManager: nil)
        #expect(model.bookStepError == .unreachable)
        #expect(state(model, credits, controller).kind == .unreachable)
        #expect(controller.busy == nil)

        await controller.tryAgain()
        #expect(controller.busy == nil)
        #expect(state(model, credits, controller).kind == .unfinishedUnlock)
        #expect(try await h.booksLeft() == 1)

        await controller.useCredit(undoManager: nil)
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
        let press = Task { await controller.useCredit(undoManager: nil) }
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

        await controller.useCredit(undoManager: nil)
        #expect(model.bookStepError == .server("no_credits"))
        #expect(state(model, credits, controller).kind == .needsCredits(newBook: nil))
        #expect(!state(model, credits, controller).showsFailure)
    }

    // MARK: - The controller alone

    private func services(useCredit: @escaping @MainActor () async -> CreditsError? = { nil },
                          refresh: @escaping @MainActor () async -> Void = {},
                          offers: @escaping @MainActor () async throws -> [PackOffer] = { [] },
                          buy: @escaping @MainActor (BookPack) async throws -> Void = { _ in }) -> BookStepController.Services {
        BookStepController.Services(useCredit: { _ in await useCredit() }, refresh: refresh, offers: offers, buy: buy)
    }

    @Test func aCreditCallDisablesEveryOtherCall() async {
        let gate = Gate()
        var calls = 0
        let controller = BookStepController(services: services(useCredit: {
            calls += 1
            await gate.pass()
            return nil
        }))
        let press = Task { await controller.useCredit(undoManager: nil) }
        while gate.entered == 0 { await Task.yield() }
        #expect(controller.busy == .credit)
        await controller.useCredit(undoManager: nil)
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
        await controller.useCredit(undoManager: nil)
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

    @Test(arguments: [CreditsError.server("local_error"), .server("not_verified"), .server("bad_request"),
                      .server("unauthorized")])
    func otherCreditErrorsShowALine(_ error: CreditsError) async {
        let controller = BookStepController(services: services(useCredit: { error }))
        await controller.useCredit(undoManager: nil)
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
        let controller = BookStepController(services: services(buy: { _ in await gate.pass() }))
        let buying = Task { await controller.buy(.books10) }
        while gate.entered == 0 { await Task.yield() }
        #expect(controller.busy == .buy(.books10))
        gate.open()
        await buying.value
        #expect(controller.busy == nil)
    }
}
