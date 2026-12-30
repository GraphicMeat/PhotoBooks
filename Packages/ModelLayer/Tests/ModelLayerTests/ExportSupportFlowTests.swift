import CoreGraphics
import Credits
import CryptoKit
import Foundation
import Observation
import PDFKit
import PhotoBookCore
import PhotoBookRender
import Synchronization
import Testing
@testable import ModelLayer

/// Every photo is the same small gray image.
private struct GrayPhotosStore: ImageStore {
    func thumbnail(for id: PhotoID, maxPixelSize: Int) async throws -> CGImage { try Self.image() }
    func fullImage(for id: PhotoID) async throws -> CGImage { try Self.image() }

    struct NoImage: Error {}

    static func image() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw NoImage() }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let image = context.makeImage() else { throw NoImage() }
        return image
    }
}

/// Fails every full-size fetch of the first export, then works.
private final class FailOnceStore: ImageStore {
    struct Offline: Error {}
    private let failing = Mutex(true)

    func stopFailing() { failing.withLock { $0 = false } }

    func thumbnail(for id: PhotoID, maxPixelSize: Int) async throws -> CGImage { try GrayPhotosStore.image() }
    func fullImage(for id: PhotoID) async throws -> CGImage {
        if failing.withLock({ $0 }) { throw Offline() }
        return try GrayPhotosStore.image()
    }
}

/// A fake credits server, an in-memory wallet and temporary folders. Never
/// the network or the Keychain.
@MainActor
private final class CreditsHarness {
    let server: FakeCreditsServer
    let wallets = InMemoryWalletStore()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ExportBookFlow-\(UUID().uuidString)")
    var archive: UnlockArchive { UnlockArchive(directory: root.appendingPathComponent("archive")) }

    init(signingKey: Data = FakeCreditsServer.testPrivateKey) {
        server = FakeCreditsServer(signingKey: signingKey)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func account(directory: URL? = nil) -> CreditsAccount {
        CreditsAccount(api: server, storefront: FakeStorefront(server: server, kind: .appStore), wallets: wallets,
                       archive: archive,
                       verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
                       directory: directory ?? root.appendingPathComponent("state"))
    }

    /// An account whose wallet holds `books` credits, optionally with lifetime.
    func account(books: Int, lifetime: Bool = false, directory: URL? = nil) async throws -> CreditsAccount {
        let account = account(directory: directory)
        await account.refresh()
        let walletID = try #require(account.account?.walletID)
        for _ in 0..<books { await server.credit(.books1, walletID: walletID) }
        if lifetime { await server.credit(.lifetime, walletID: walletID) }
        await account.refresh()
        return account
    }

    func booksLeft() async throws -> Int? {
        await server.booksLeft(walletID: try #require(try wallets.wallet(in: .production)).walletID)
    }

    func resumeEverything() async {
        for call in [FakeCreditsServer.Call.createWallet, .appleWallet, .recoverWallet, .resendRecoveryCode, .account,
                     .submitAppleTransaction, .offers, .checkout, .unlock] {
            await server.resume(call)
        }
    }

    func pauseEverything() async {
        for call in [FakeCreditsServer.Call.createWallet, .appleWallet, .recoverWallet, .resendRecoveryCode, .account,
                     .submitAppleTransaction, .offers, .checkout, .unlock] {
            await server.pause(call)
        }
    }
}

@MainActor
@Suite struct ExportSupportFlowTests {
    /// A Blurb small square book: a cover and `standardCount` pages, with
    /// `photos` distinct photos placed round-robin on the standard pages.
    private func book(standardCount: Int = 20, photos: Int = 10) -> Book {
        let preset = PresetLibrary.preset(id: "blurb-small-square")!
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.pages = [Page(role: .cover, origin: .template(id: "cover-hero"))]
        book.pages += (0..<standardCount).map { _ in Page(role: .standard, origin: .template(id: "hero-inset")) }
        place(photos, prefix: "p", in: &book)
        return book
    }

    /// Adds `count` new photos with their own IDs and capture dates.
    private func place(_ count: Int, prefix: String, in book: inout Book) {
        let standard = book.pages.indices.filter { book.pages[$0].role == .standard }
        let offset = book.photoLibrary.count
        for index in 0..<count {
            let id = PhotoID(rawValue: "\(prefix)\(index)")
            book.photoLibrary.append(PhotoRef(
                id: id, source: .photoKit(localIdentifier: id.rawValue), pixelWidth: 6000, pixelHeight: 4000,
                captureDate: Date(timeIntervalSince1970: 1_700_000_000 + Double((offset + index) * 60))))
            book.pages[standard[(offset + index) % standard.count]].photoSlots.append(
                PhotoSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), photoID: id))
        }
    }

    private func undoManager() -> UndoManager {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        return undoManager
    }

    private func model(_ document: BookDocument, credits: CreditsAccount,
                       store: any ImageStore = GrayPhotosStore(), undo: UndoManager? = nil) -> ExportModel {
        ExportModel(document: document, imageStore: store, credits: credits, undoManager: { undo })
    }

    /// A document whose own record covers its photos, paid with one credit.
    private func paidDocument(_ h: CreditsHarness, book: Book? = nil) async throws -> (BookDocument, CreditsAccount) {
        let payer = try await h.account(books: 1)
        let book = book ?? self.book()
        let record = try await payer.unlock(placed: book.placedFingerprints)
        // Remove the archive copy: the book's own receipt has to do it.
        try? FileManager.default.removeItem(at: h.archive.directory)
        return (BookDocument(book: book, unlocks: UnlockFile(records: [record])), h.account())
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 where !(await condition()) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await condition())
    }

    private func exportSingleFile(_ model: ExportModel) async throws -> PDFDocument {
        model.exportSingleFileToTemporary()
        try await waitUntil { model.renderedDocument != nil }
        let rendered = try #require(model.renderedDocument)
        model.finishSingleFile(at: FileManager.default.temporaryDirectory.appendingPathComponent("unused.pdf"))
        return try #require(PDFDocument(data: rendered.data))
    }

    // MARK: - The step

    @Test func lockedBooksSeeTheBookStepBeforeChoosingAnExport() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: h.account())
        model.begin()
        #expect(model.showsBookStep)
        #expect(model.entitlement == .locked(newPhotos: 10, placed: 10, wasPaid: false))
        model.continueFromPreflight()
        #expect(model.phase == .book)
        model.continueFromBook()
        #expect(model.phase == .choosingDestination)
    }

    @Test func paidBooksSkipTheBookStep() async throws {
        let h = CreditsHarness()
        let (document, credits) = try await paidDocument(h)
        let model = model(document, credits: credits)
        model.begin()
        #expect(model.entitlement == .unlocked(newPhotos: 0))
        #expect(!model.showsBookStep)
        model.continueFromPreflight()
        #expect(model.phase == .choosingDestination)
    }

    @Test func unlimitedBooksSkipTheBookStep() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 0, lifetime: true))
        model.begin()
        #expect(model.entitlement == .unlimited)
        #expect(!model.showsBookStep)
    }

    @Test func continueFromBookOnlyWorksOnTheBookStep() {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: h.account())
        model.begin()
        model.continueFromBook()
        #expect(model.phase == .preflight)
    }

    @Test func backWalksThroughEveryStepOfALockedBook() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 1))
        model.goBack()
        #expect(model.phase == .idle)
        model.begin(.digital)
        model.goBack()
        #expect(model.phase == .preflight, "The first step has nothing before it")
        model.continueFromPreflight()
        model.continueFromBook()
        model.goBack()
        #expect(model.phase == .book)
        model.goBack()
        #expect(model.phase == .preflight)

        // Paid on the step: back and forward again still works.
        model.continueFromPreflight()
        await model.useCredit(undoManager: nil)
        #expect(model.entitlement == .unlocked(newPhotos: 0))
        model.goBack()
        #expect(model.phase == .preflight)
        model.continueFromPreflight()
        #expect(model.phase == .book)
    }

    @Test func backSkipsTheBookStepWhenTheExportHasNone() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 0, lifetime: true))
        model.begin(.digital)
        model.continueFromPreflight()
        #expect(model.phase == .choosingDestination)
        model.goBack()
        #expect(model.phase == .preflight)
    }

    @Test func aBookWithoutPlacedPhotosIsLocked() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book(photos: 0)), credits: try await h.account(books: 3))
        model.begin()
        #expect(model.entitlement == .locked(newPhotos: 0, placed: 0, wasPaid: false))
        #expect(model.showsBookStep)
    }

    // MARK: - Sponsor pages

    @Test func lockedBookExportsWithSponsorPages() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: h.account())
        model.begin()
        let document = try await exportSingleFile(model)
        #expect(document.pageCount == 21 + 2)
        #expect(!document.allowsDocumentChanges)
    }

    @Test func unlockingOnTheStepRemovesThemFromTheVeryNextExport() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        model.continueFromPreflight()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == nil)
        #expect(model.phase == .book, "the user sees the result on the step")
        #expect(model.showsBookStep, "the tracker keeps its Book step")
        #expect(model.entitlement == .unlocked(newPhotos: 0))
        #expect(document.unlocks.records.count == 1)
        #expect(try await h.booksLeft() == 0)
        model.continueFromBook()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        #expect(!pdf.allowsDocumentChanges, "paid PDFs stay locked too")
    }

    /// Closing the flow does not stop a credit call. Opened again, the
    /// model still says it runs, so the step keeps Continue disabled.
    @Test func aCreditCallStillShowsAsRunningAfterTheFlowIsOpenedAgain() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 1))
        model.begin()
        model.continueFromPreflight()
        #expect(!model.isUsingCredit)
        await h.server.pause(.unlock)
        let press = Task { await model.useCredit(undoManager: undoManager()) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        #expect(model.isUsingCredit)
        model.dismissFlow()
        model.begin()
        model.continueFromPreflight()
        #expect(model.phase == .book)
        #expect(model.isUsingCredit)
        await h.server.resume(.unlock)
        await press.value
        #expect(!model.isUsingCredit)
        #expect(model.entitlement == .unlocked(newPhotos: 0))
        #expect(try await h.booksLeft() == 0)
    }

    @Test func paidBookWithTheServerDownExportsCleanWithoutAnyNetworkCall() async throws {
        let h = CreditsHarness()
        let (document, credits) = try await paidDocument(h)
        // Every call would wait until the test releases it.
        await h.pauseEverything()
        let before = await h.server.requests
        let model = model(document, credits: credits)
        model.begin()
        model.continueFromPreflight()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        #expect(await h.server.requests == before)
        await h.resumeEverything()
    }

    @Test func aFailedRenderAndRetryKeepTheSameBalance() async throws {
        let h = CreditsHarness()
        let store = FailOnceStore()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 2), store: store)
        model.begin()
        model.continueFromPreflight()
        await model.useCredit(undoManager: undoManager())
        model.continueFromBook()
        #expect(try await h.booksLeft() == 1)

        model.exportSingleFileToTemporary()
        try await waitUntil {
            if case .failed = model.phase { return true }
            return false
        }
        #expect(try await h.booksLeft() == 1)
        store.stopFailing()
        model.retry()
        try await waitUntil { model.renderedDocument != nil }
        let rendered = try #require(model.renderedDocument)
        let pdf = try #require(PDFDocument(data: rendered.data))
        #expect(pdf.pageCount == 21)
        #expect(try await h.booksLeft() == 1)
        #expect(await h.server.count(.unlock) == 1)
    }

    @Test func goingPastHalfNewPhotosBringsTheStepBackWithTheCounts() async throws {
        let h = CreditsHarness()
        let (document, credits) = try await paidDocument(h)
        let model = model(document, credits: credits)
        document.mutate({ place(10, prefix: "q", in: &$0) }, undoManager: nil)
        model.begin()
        #expect(model.entitlement == .unlocked(newPhotos: 10), "exactly half are new")
        #expect(!model.showsBookStep)

        document.mutate({ place(1, prefix: "r", in: &$0) }, undoManager: nil)
        model.begin()
        #expect(model.entitlement == .locked(newPhotos: 11, placed: 21, wasPaid: true))
        #expect(model.showsBookStep)
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21 + 2)
    }

    @Test func blurbPairIsSponsoredAndItsSpineCountsTheAddedPages() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportSupportFlow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func coverWidth(_ model: ExportModel) async throws -> (interior: Int, cover: CGFloat) {
            model.begin(.blurb)
            model.exportBlurbPair(into: folder)
            try await waitUntil {
                if case .finished = model.phase { return true }
                return false
            }
            guard case .finished(let urls) = model.phase else { throw CocoaError(.fileReadUnknown) }
            let interior = try #require(PDFDocument(url: urls[0]))
            let cover = try #require(PDFDocument(url: urls[1])?.page(at: 0))
            return (interior.pageCount, cover.bounds(for: .mediaBox).width)
        }

        let h = CreditsHarness()
        let free = try await coverWidth(model(BookDocument(book: book()), credits: h.account()))
        let (document, credits) = try await paidDocument(h)
        let paid = try await coverWidth(model(document, credits: credits))
        #expect(free.interior == 20 + Sponsorship.printedPageCount)
        #expect(paid.interior == 20)
        let preset = PresetLibrary.preset(id: "blurb-small-square")!
        let added = CGFloat(Double(Sponsorship.printedPageCount) * preset.spinePerPage * 72)
        #expect(abs(free.cover - paid.cover - added) < 0.5)
    }

    @Test func preflightOnlyCountsSponsorPagesForLockedBooks() async throws {
        let preset = PresetLibrary.preset(id: "blurb-small-square")!
        let full = book(standardCount: preset.maxPages - 1)
        let h = CreditsHarness()
        let free = model(BookDocument(book: full), credits: h.account())
        free.begin()
        #expect(!free.issues.isEmpty)
        let (document, credits) = try await paidDocument(h, book: full)
        let paid = model(document, credits: credits)
        paid.begin()
        #expect(paid.issues.isEmpty)
    }

    // MARK: - Unlimited

    @Test func unlimitedAndOnlineTheBookGainsARecordWithNoCreditUsed() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 1, lifetime: true))
        model.begin()
        model.continueFromPreflight()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await waitUntil { document.unlocks.records.count == 1 }
        #expect(try await h.booksLeft() == 1)
        #expect(await h.server.count(.unlock) == 1)
    }

    @Test func unlimitedExportNeverWaitsForTheBackgroundUnlock() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 0, lifetime: true))
        // The unlock call never returns until the test releases it.
        await h.server.pause(.unlock)
        model.begin()
        model.continueFromPreflight()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await waitUntil { await h.server.count(.unlock) == 1 }
        #expect(document.unlocks.records.isEmpty, "the unlock was sent and is still waiting")
        await h.server.resume(.unlock)
        try await waitUntil { document.unlocks.records.count == 1 }
    }

    /// Offline with a valid pass: clean and silent, no unlock is sent, and
    /// nothing is saved that would later ask to finish paying.
    @Test func unlimitedWithTheServerDownExportsCleanAndStaysSilent() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let credits = try await h.account(books: 1, lifetime: true)
        let model = model(document, credits: credits)
        await h.server.setOffline(true)
        model.begin()
        model.continueFromPreflight()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await waitUntil {
            let sent = await h.server.count(.unlock)
            return credits.isUnreachable || sent > 0
        }
        #expect(await h.server.count(.unlock) == 0)
        #expect(document.unlocks.records.isEmpty)
        #expect(model.bookStepError == nil)
        #expect(model.phase == .finished([FileManager.default.temporaryDirectory.appendingPathComponent("unused.pdf")]))

        await h.server.setOffline(false)
        await h.server.setUnlimited(nil, walletID: try #require(credits.account?.walletID))
        let relaunched = h.account()
        await relaunched.refresh()
        #expect(!relaunched.hasPendingUnlock(for: document.book.placedFingerprints))
        #expect(try await h.booksLeft() == 1)
    }

    /// Lifetime was refunded and the app has not read the account since:
    /// the pass and the cached account still say lifetime. The export's
    /// background unlock must not spend one of the pack credits.
    @Test func aRefundedLifetimeNotReadYetSpendsNoCredit() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let credits = try await h.account(books: 1, lifetime: true)
        await h.server.setUnlimited(nil, walletID: try #require(credits.account?.walletID))
        #expect(credits.entitlement(placed: document.book.placedFingerprints, records: []) == .unlimited)
        let model = model(document, credits: credits)
        model.begin()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await waitUntil {
            let sent = await h.server.count(.unlock)
            return credits.account?.unlimited == nil || sent > 0
        }
        #expect(await h.server.count(.unlock) == 0)
        #expect(try await h.booksLeft() == 1)
        #expect(document.unlocks.records.isEmpty)
    }

    @Test func unlimitedSendsNoUnlockWhenAReceiptAlreadyCoversTheBook() async throws {
        let h = CreditsHarness()
        let payer = try await h.account(books: 1, lifetime: true)
        let book = book()
        let record = try await payer.unlock(placed: book.placedFingerprints)
        // Only the book's own receipt covers it, not the archive.
        try FileManager.default.removeItem(at: h.archive.directory)
        let credits = h.account()
        #expect(credits.entitlement(placed: book.placedFingerprints, records: []) == .unlimited)
        let document = BookDocument(book: book, unlocks: UnlockFile(records: [record]))
        let model = model(document, credits: credits)
        model.begin()
        _ = try await exportSingleFile(model)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.server.count(.unlock) == 1, "only the payer's own unlock")
    }

    @Test func theBackgroundUnlockIsSafeAfterTheWindowClosed() async throws {
        let h = CreditsHarness()
        let credits = try await h.account(books: 0, lifetime: true)
        await h.server.pause(.unlock)
        weak var closedDocument: BookDocument?
        let placed: [PhotoFingerprint]
        do {
            let document = BookDocument(book: book())
            placed = document.book.placedFingerprints
            closedDocument = document
            let model = model(document, credits: credits, undo: undoManager())
            model.begin()
            _ = try await exportSingleFile(model)
            try await waitUntil { await h.server.count(.unlock) == 1 }
            model.dismissFlow()
        }
        #expect(closedDocument == nil, "the background unlock does not keep the window's document")
        await h.server.resume(.unlock)
        try await waitUntil { !credits.archivedRecords(covering: placed).isEmpty }
    }

    // MARK: - Repair

    @Test func anArchivedReceiptMissingFromTheBookIsAddedAtExport() async throws {
        let h = CreditsHarness()
        let payer = try await h.account(books: 1)
        let book = book()
        let record = try await payer.unlock(placed: book.placedFingerprints)
        // The book file lost its receipt; a later launch reads the archive.
        let credits = h.account()
        let document = BookDocument(book: book)
        let undo = undoManager()
        let closedGroups = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidCloseUndoGroup, object: undo, queue: nil) { _ in closedGroups.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        let before = await h.server.requests
        let model = model(document, credits: credits, undo: undo)
        model.begin()
        #expect(!model.showsBookStep)
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        #expect(document.unlocks.records == [record])
        #expect(closedGroups.withLock { $0 } == 1, "added with the window's undo manager")
        #expect(await h.server.requests == before, "no network call")
    }

    @Test func anOwnReceiptThatNoLongerVerifiesIsRepairedFromTheArchive() async throws {
        let h = CreditsHarness()
        let payer = try await h.account(books: 1)
        let book = book()
        let record = try await payer.unlock(placed: book.placedFingerprints)
        let forged = UnlockRecord(receipt: "v1.forged.signature", baseline: book.placedFingerprints)
        let document = BookDocument(book: book, unlocks: UnlockFile(records: [forged]))
        let model = model(document, credits: h.account(), undo: undoManager())
        model.begin()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        #expect(document.unlocks.records == [forged, record], "the invalid record stays in the file")
    }

    @Test func anOwnReceiptThatNoLongerVerifiesGetsTheLifetimeUnlock() async throws {
        let h = CreditsHarness()
        let credits = try await h.account(books: 0, lifetime: true)
        let book = book()
        let forged = UnlockRecord(receipt: "v1.forged.signature", baseline: book.placedFingerprints)
        let document = BookDocument(book: book, unlocks: UnlockFile(records: [forged]))
        let model = model(document, credits: credits)
        model.begin()
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await waitUntil { document.unlocks.records.count == 2 }
        #expect(document.unlocks.records.first == forged)
        #expect(await h.server.count(.unlock) == 1)
    }

    @Test func lifetimeExportsAnEmptyBookCleanAndSendsNoUnlock() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book(photos: 0))
        let model = model(document, credits: try await h.account(books: 0, lifetime: true))
        model.begin()
        #expect(!model.showsBookStep)
        let pdf = try await exportSingleFile(model)
        #expect(pdf.pageCount == 21)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await h.server.count(.unlock) == 0)
        #expect(document.unlocks.records.isEmpty)
    }

    // MARK: - Using a credit

    @Test func twoQuickPressesSpendOneCredit() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 2))
        model.begin()
        model.continueFromPreflight()
        await h.server.pause(.unlock)
        let undo = undoManager()
        let first = Task { await model.useCredit(undoManager: undo) }
        let second = Task { await model.useCredit(undoManager: undo) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        try await Task.sleep(for: .milliseconds(100))
        await h.server.resume(.unlock)
        await first.value
        await second.value
        await model.useCredit(undoManager: undo)
        #expect(await h.server.count(.unlock) == 1)
        #expect(try await h.booksLeft() == 1)
        #expect(document.unlocks.records.count == 1)
    }

    @Test func aSecondPressAfterReplacingThePhotosStillSpendsOneCredit() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 2))
        model.begin()
        model.continueFromPreflight()
        await h.server.pause(.unlock)
        let undo = undoManager()
        let first = Task { await model.useCredit(undoManager: undo) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        // Every photo replaced while the call runs: to the account this is another book.
        document.mutate({ book in
            book.photoLibrary = []
            for index in book.pages.indices { book.pages[index].photoSlots = [] }
            place(10, prefix: "q", in: &book)
            // Other sizes, so no new photo matches an old one by date and size.
            for index in book.photoLibrary.indices { book.photoLibrary[index].pixelHeight = 4500 }
        }, undoManager: nil)
        #expect(model.entitlement == .locked(newPhotos: 10, placed: 10, wasPaid: false))
        let second = Task { await model.useCredit(undoManager: undo) }
        try await Task.sleep(for: .milliseconds(100))
        await h.server.resume(.unlock)
        await first.value
        await second.value
        #expect(await h.server.count(.unlock) == 1)
        #expect(try await h.booksLeft() == 1)
        #expect(document.unlocks.records.count == 1)
    }

    @Test func anEditDuringTheCallKeepsTheBaselineThatWasPaidFor() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let paidFor = document.book.placedFingerprints
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        await h.server.pause(.unlock)
        let press = Task { await model.useCredit(undoManager: undoManager()) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        document.mutate({ place(3, prefix: "q", in: &$0) }, undoManager: nil)
        await h.server.resume(.unlock)
        await press.value
        #expect(document.unlocks.records.map(\.baseline) == [paidFor])
        #expect(model.entitlement == .unlocked(newPhotos: 3))
    }

    @Test func anUnfinishedUnlockFinishesAtBalanceZero() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        model.continueFromPreflight()
        // The server spends the credit but the reply is lost.
        await h.server.fail(.unlock, .after(.unreachable))
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .unreachable)
        #expect(model.hasPendingUnlock)
        #expect(try await h.booksLeft() == 0)

        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == nil, "cleared at the next attempt")
        #expect(!model.hasPendingUnlock)
        #expect(document.unlocks.records.count == 1)
        #expect(try await h.booksLeft() == 0)
        #expect(await h.server.count(.unlock) == 2)
    }

    @Test func noCreditsIsReportedAndClearedByBegin() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 0))
        model.begin()
        model.continueFromPreflight()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .server("no_credits"))
        model.begin()
        #expect(model.bookStepError == nil)
    }

    @Test func anEmptyBookGivesAnErrorAndNoServerCall() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book(photos: 0))
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        let before = await h.server.requests
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .server("bad_request"))
        #expect(await h.server.requests == before)
        #expect(document.unlocks.records.isEmpty)
    }

    @Test func aReceiptThatDoesNotVerifyIsReported() async throws {
        let h = CreditsHarness(signingKey: Curve25519.Signing.PrivateKey().rawRepresentation)
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .server("not_verified"))
        #expect(document.unlocks.records.isEmpty)
    }

    @Test func aLocalFailureIsReportedAsALocalError() async throws {
        let h = CreditsHarness()
        // The state folder is a file, so the unlock request cannot be saved.
        try FileManager.default.createDirectory(at: h.root, withIntermediateDirectories: true)
        let blocked = h.root.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let model = model(BookDocument(book: book()), credits: try await h.account(books: 1, directory: blocked))
        model.begin()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .server("local_error"))
        #expect(await h.server.count(.unlock) == 0)
    }

    @Test func dismissingTheFlowDuringTheCallIsNotAnError() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let model = model(document, credits: try await h.account(books: 1))
        model.begin()
        model.continueFromPreflight()
        await h.server.pause(.unlock)
        let press = Task { await model.useCredit(undoManager: undoManager()) }
        try await waitUntil { await h.server.count(.unlock) == 1 }
        model.dismissFlow()
        await h.server.resume(.unlock)
        await press.value
        #expect(model.bookStepError == nil)
        #expect(document.unlocks.records.count == 1, "the credit was spent, so the book keeps its receipt")
    }

    // MARK: - Observation

    @Test func theEntitlementReportsDocumentAndAccountChanges() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: book())
        let credits = try await h.account(books: 1)
        let model = model(document, credits: credits)

        func changes(_ change: () async throws -> Void) async rethrows -> Bool {
            let changed = Mutex(false)
            withObservationTracking { _ = model.entitlement } onChange: { changed.withLock { $0 = true } }
            try await change()
            return changed.withLock { $0 }
        }

        #expect(await changes { document.mutate({ place(1, prefix: "q", in: &$0) }, undoManager: nil) })
        let record = try await credits.unlock(placed: document.book.placedFingerprints)
        #expect(await changes { document.addUnlock(record, undoManager: nil) })
        #expect(try await changes {
            await h.server.credit(.lifetime, walletID: try #require(credits.account?.walletID))
            await credits.refresh()
        })
        #expect(model.entitlement == .unlimited)
    }

    // MARK: - Books that cost more than one credit

    private func customBook() -> Book {
        var book = book()
        book.presetID = "custom-9.1x10.2"
        return book
    }

    @Test func aCustomSizeSpendsFourCreditsAndKeepsItsReceipts() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: customBook())
        let model = model(document, credits: try await h.account(books: 5))
        model.begin()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == nil)
        #expect(try await h.booksLeft() == 1)
        #expect(document.unlocks.records.count == 4)
        // The book's own receipts are enough on another Mac.
        try? FileManager.default.removeItem(at: h.archive.directory)
        let elsewhere = self.model(document, credits: h.account())
        #expect(elsewhere.entitlement == .unlocked(newPhotos: 0))
    }

    @Test func tooFewCreditsSpendNone() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: customBook()), credits: try await h.account(books: 3))
        model.begin()
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .server("no_credits"))
        #expect(try await h.booksLeft() == 3)
    }

    @Test func aCustomSizeInterruptedHalfwayAsksOnlyForTheRest() async throws {
        let h = CreditsHarness()
        let document = BookDocument(book: customBook())
        let model = model(document, credits: try await h.account(books: 4))
        model.begin()
        await h.server.fail(.unlock, .after(.unreachable))
        await model.useCredit(undoManager: undoManager())
        #expect(model.bookStepError == .unreachable)
        #expect(try await h.booksLeft() == 3)
        await model.useCredit(undoManager: undoManager())
        #expect(model.entitlement == .unlocked(newPhotos: 0))
        #expect(try await h.booksLeft() == 0)
    }

    @Test func aCustomSizeWithLifetimeShowsTheBookStep() async throws {
        let h = CreditsHarness()
        let model = model(BookDocument(book: customBook()), credits: try await h.account(books: 0, lifetime: true))
        model.begin()
        #expect(model.showsBookStep)
        #expect(model.entitlement == .locked(newPhotos: 10, placed: 10, wasPaid: false, creditsNeeded: 4))
    }
}
