import AppSupport
import Combine
import Credits
import Foundation
import Observation
import os
import PhotoBookCore
import PhotoBookRender

/// Combined progress for the Blurb two-file flow (D11), weighted by sheet
/// count: the interior's S sheets span [0, S/(S+1)); the cover finishes
/// the bar.
struct BlurbProgress: Sendable {
    let interiorSheets: Double
    var totalSheets: Double { interiorSheets + 1 }
    func duringInterior(_ value: Double) -> Double { value * interiorSheets / totalSheets }
    func duringCover(_ value: Double) -> Double { (interiorSheets + value) / totalSheets }
}

/// Keeps the sandbox open on the export destination for as long as the flow
/// shows it. iOS hands back security-scoped URLs from the document picker:
/// without an open scope the app cannot read the PDF it just wrote, so the
/// page-flip preview, Share and Quick Look all come up empty — and a file
/// inside a picked folder is only readable while the *folder's* scope is
/// open, which is why the Blurb pair holds the folder, not the two files.
/// macOS grants access through the panel itself, where opening a scope is a
/// harmless no-op.
private final class DestinationAccess {
    private let url: URL
    private let opened: Bool

    init(_ url: URL) {
        self.url = url
        opened = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if opened { url.stopAccessingSecurityScopedResource() }
    }
}

/// Sequences one export flow (D11): preflight list → destination → progress
/// → finished/failed. One instance per document window (it lives on
/// `BookSession` like the editor model); `begin(_:)` resets it for a fresh
/// run. All UI state is main-actor; the render itself runs in `exportTask`
/// and reports back through the @Sendable progress callback.
@Observable @MainActor
public final class ExportModel {

    /// The user-facing export choices: the contract's `PDFTarget`s grouped
    /// the way the menu offers them (Blurb = the interior + cover pair).
    public enum ExportTarget: String, CaseIterable {
        case blurb
        case genericPrint
        case digital

        /// The single-file targets' PDF flavor (Blurb resolves to two
        /// exports inside `exportBlurbPair`).
        var singleFileTarget: PDFTarget? {
            switch self {
            case .blurb: nil
            case .genericPrint: .genericPrint(includeBleed: true)
            case .digital: .digital
            }
        }
    }

    public enum Phase: Equatable {
        case idle
        case preflight
        case book
        case choosingDestination
        case exporting(Double)
        case failed(message: String, retryIDs: [PhotoID])
        case finished([URL])
    }

    /// What to re-run on Retry (D2: the second run is cheap because
    /// downloads persist below the store).
    private enum Destination {
        case blurbFolder(URL)
        case temporaryFile
    }

    @ObservationIgnored private let document: BookDocument
    @ObservationIgnored private let imageStore: any ImageStore
    @ObservationIgnored private let credits: CreditsAccount
    /// The window's undo manager, for receipts added outside `useCredit`.
    @ObservationIgnored private let undoManager: @MainActor () -> UndoManager?
    @ObservationIgnored private var documentChanges: AnyCancellable?
    @ObservationIgnored private var creditTask: Task<Void, Never>?
    /// Bumped on every document change: `BookDocument` is an
    /// `ObservableObject`, which Observation does not see.
    private var documentRevision = 0
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var lastDestination: Destination?
    @ObservationIgnored private var destinationAccess: DestinationAccess?

    public private(set) var phase: Phase = .idle
    public private(set) var target: ExportTarget = .digital
    public private(set) var issues: [PreflightIssue] = []
    /// Whether this export shows the book step, decided in `begin`. It stays
    /// while the step shows the result of using a credit.
    public private(set) var showsBookStep = false
    /// Why the last `useCredit` failed; cleared at the next attempt and in `begin`.
    public private(set) var bookStepError: CreditsError?
    /// A credit call runs, even one started before the flow was closed and
    /// opened again: the step must not start a locked export meanwhile.
    public private(set) var isUsingCredit = false

    /// May this book be exported without sponsor pages, from the photos
    /// placed now and the receipts in memory. No disk, no network.
    public var entitlement: BookEntitlement {
        _ = documentRevision
        return credits.entitlement(placed: document.book.placedFingerprints, records: document.unlocks.records,
                                   price: document.book.price)
    }

    /// An unlock for this book was sent but its answer never arrived. Using
    /// a credit finishes it, free if the server already spent the credit.
    public var hasPendingUnlock: Bool {
        _ = documentRevision
        return credits.hasPendingUnlock(for: document.book.placedFingerprints)
    }

    /// Set by the single-file path once rendering succeeds; the flow view
    /// hands it to `.fileExporter`.
    public var renderedDocument: PDFExportDocument?

    public init(document: BookDocument, imageStore: any ImageStore, credits: CreditsAccount,
                undoManager: @escaping @MainActor () -> UndoManager? = { nil }) {
        self.document = document
        self.imageStore = imageStore
        self.credits = credits
        self.undoManager = undoManager
        documentChanges = document.objectWillChange.sink { [weak self] _ in
            // The document only changes on the main actor.
            MainActor.assumeIsolated { self?.documentRevision &+= 1 }
        }
    }

    var preset: PrintPreset {
        PresetLibrary.preset(id: document.book.presetID) ?? PresetLibrary.all()[0]
    }

    public var summary: PreflightSummary { PreflightSummary(issues: issues) }

    public var book: Book { document.book }

    public var isFlowPresented: Bool { phase != .idle }

    public var defaultSingleFilename: String {
        ExportFilenames.sanitized(title: document.book.title)
            + (target == .genericPrint ? "-print" : "")
    }

    // MARK: Flow steps

    /// Opens the export flow, preserving the last selected format.
    public func begin() {
        begin(target)
    }

    /// Changes the format only while configuring the export.
    public func selectTarget(_ target: ExportTarget) {
        guard phase == .choosingDestination else { return }
        self.target = target
    }

    /// Runs before the book is checked: the editor puts in what is being typed.
    @ObservationIgnored public var willBegin: (() -> Void)?

    /// Runs preflight and opens the export flow.
    public func begin(_ target: ExportTarget) {
        willBegin?()
        exportTask?.cancel()
        self.target = target
        renderedDocument = nil
        lastDestination = nil
        destinationAccess = nil
        bookStepError = nil
        showsBookStep = !entitlement.isClean
        checkBook()
    }

    private func checkBook() {
        let sponsored = !entitlement.isClean
        issues = Preflight.check(document.book, preset: preset,
                                 sponsorPages: target == .blurb
                                     ? ExportPlan.addedBlurbPages(document.book, sponsored: sponsored)
                                     : sponsored ? Sponsorship.printedPageCount : 0)
        phase = .preflight
    }

    /// Preflight → book step (locked books) → destination. Blocked while blocking
    /// issues exist (the button is also disabled — this is the model-side
    /// guarantee).
    public func continueFromPreflight() {
        guard !summary.hasBlockingIssues else { return }
        phase = showsBookStep ? .book : .choosingDestination
    }

    public func continueFromBook() {
        guard phase == .book else { return }
        phase = .choosingDestination
    }

    /// One step back. The first step, a running export and a finished one
    /// have none: a running export is cancelled instead.
    public func goBack() {
        switch phase {
        case .book:
            // Checked again: a credit used on the step removed the sponsor pages.
            checkBook()
        case .choosingDestination:
            if showsBookStep { phase = .book } else { checkBook() }
        case .failed:
            phase = .choosingDestination
        case .idle, .preflight, .exporting, .finished:
            break
        }
    }

    /// Spends the credits the book still needs on the photos placed now and
    /// adds each receipt to the book. If it stops halfway, the credits spent
    /// so far stay with the book and only the rest is asked for next time. The phase stays: the step shows the result. A second press
    /// while the first runs waits for it. Does nothing once the book is
    /// unlocked. Works at balance 0 too: an unfinished unlock may already
    /// be paid for.
    public func useCredit(undoManager: UndoManager?) async {
        if let creditTask { return await creditTask.value }
        let task = Task { await spendCredit(undoManager: undoManager) }
        creditTask = task
        isUsingCredit = true
        await task.value
        creditTask = nil
        isUsingCredit = false
    }

    private func spendCredit(undoManager: UndoManager?) async {
        bookStepError = nil
        let placed = document.book.placedFingerprints
        guard case .locked = entitlement else { return }
        let missing = credits.missingCredits(placed: placed, records: document.unlocks.records, price: document.book.price)
        do {
            for (done, credit) in missing.enumerated() {
                // Never starts on a book the balance cannot finish. The last
                // credit is the server's to refuse.
                let left = missing.count - done
                if left > 1, !credits.hasPendingUnlock(for: placed), let account = credits.account,
                   account.booksLeft < left {
                    throw CreditsError.server("no_credits")
                }
                // The record keeps the baseline it was paid for, even if the
                // book changed during the call.
                let record = try await credits.unlock(placed: placed, credit: credit)
                document.addUnlock(record, undoManager: undoManager)
            }
        } catch is CreditsBusy {
            // A wallet call from "Books and purchases" runs: nothing was
            // sent, and there is nothing to show.
        } catch {
            bookStepError = Self.bookStepError(for: error)
        }
    }

    /// Every failure becomes a `CreditsError` the step can show.
    static func bookStepError(for error: Error) -> CreditsError {
        switch error {
        case let error as CreditsError:
            error
        // No photos to pay for: the request itself is wrong, and trying
        // again does not help.
        case UnlockError.emptyBook:
            .server("bad_request")
        // The server's receipt does not verify. Trying again gets the same
        // receipt back, so it is not a connection problem.
        case UnlockError.invalidReceipt:
            .server("not_verified")
        // A local failure, such as saving the request to disk: nothing was
        // sent. Logged by type and code only, never with photo names.
        default:
            logged(error)
        }
    }

    private static func logged(_ error: Error) -> CreditsError {
        let nsError = error as NSError
        let kind = String(describing: type(of: error))
        exportLog.error("Using a credit failed locally: \(kind, privacy: .public) \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
        return .server("local_error")
    }

    public func dismissFlow() {
        exportTask?.cancel()
        exportTask = nil
        destinationAccess = nil
        phase = .idle
    }

    public func cancelExport() {
        exportTask?.cancel()
    }

    public func retry() {
        switch lastDestination {
        case .blurbFolder(let url): exportBlurbPair(into: url)
        case .temporaryFile: exportSingleFileToTemporary()
        case nil: phase = .choosingDestination
        }
    }

    // MARK: Blurb pair (folder destination — D11)

    /// Writes `<Title>-interior.pdf` + `<Title>-cover.pdf` straight into the
    /// picked folder, with one combined progress bar (`BlurbProgress`).
    public func exportBlurbPair(into folder: URL) {
        lastDestination = .blurbFolder(folder)
        let book = document.book
        let preset = preset
        let store = imageStore
        let interiorURL = folder.appendingPathComponent(ExportFilenames.interior(title: book.title))
        let coverURL = folder.appendingPathComponent(ExportFilenames.cover(title: book.title))
        let sponsorship = sponsorshipForThisExport()
        let combined = BlurbProgress(
            interiorSheets: Double(book.pages.count(where: { $0.role == .standard })))
        destinationAccess = DestinationAccess(folder)
        phase = .exporting(0)
        exportTask = Task {
            do {
                try await PDFExporter().export(book, preset: preset, target: .blurbInterior,
                                               imageStore: store, to: interiorURL,
                                               sponsorship: sponsorship) { value in
                    Task { @MainActor [weak self] in
                        self?.noteProgress(combined.duringInterior(value))
                    }
                }
                try await PDFExporter().export(book, preset: preset, target: .blurbCover,
                                               imageStore: store, to: coverURL,
                                               sponsorship: sponsorship) { value in
                    Task { @MainActor [weak self] in
                        self?.noteProgress(combined.duringCover(value))
                    }
                }
                phase = .finished([interiorURL, coverURL])
            } catch {
                handle(error)
            }
        }
    }

    // MARK: Single file (temp render, then .fileExporter places it — D11)

    public func exportSingleFileToTemporary() {
        guard let pdfTarget = target.singleFileTarget else { return }
        lastDestination = .temporaryFile
        let book = document.book
        let preset = preset
        let store = imageStore
        let sponsorship = sponsorshipForThisExport()
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooks-export-\(UUID().uuidString).pdf")
        phase = .exporting(0)
        exportTask = Task {
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            do {
                try await PDFExporter().export(book, preset: preset, target: pdfTarget,
                                               imageStore: store, to: temporaryURL,
                                               sponsorship: sponsorship) { value in
                    Task { @MainActor [weak self] in self?.noteProgress(value) }
                }
                renderedDocument = PDFExportDocument(data: try Data(contentsOf: temporaryURL))
                // The flow view presents .fileExporter when renderedDocument
                // is set; `finishSingleFile(at:)` runs on save completion.
            } catch {
                handle(error)
            }
        }
    }

    public func finishSingleFile(at url: URL?) {
        renderedDocument = nil
        if let url {
            destinationAccess = DestinationAccess(url)
            phase = .finished([url])
        } else {
            phase = .choosingDestination      // save panel cancelled
        }
    }

    // MARK: Internals

    /// Decided once per export, when rendering starts, not in `begin`: a
    /// credit used on the book step takes effect on the very next export.
    /// Also gives the book a receipt it lacks: one from the archive, or for
    /// an unlimited wallet one unlocked in the background.
    private func sponsorshipForThisExport() -> Sponsorship? {
        let placed = document.book.placedFingerprints
        let entitlement = entitlement
        // Only a receipt that still verifies counts. One that does not stays
        // in the file, and the book gets a good one next to it.
        if !credits.ownRecordsCover(placed, records: document.unlocks.records, price: document.book.price) {
            let archived = credits.archivedRecords(covering: placed)
            archived.forEach { document.addUnlock($0, undoManager: undoManager()) }
            if archived.isEmpty, entitlement == .unlimited {
                unlockInBackground(placed)
            }
        }
        return entitlement.isClean ? nil : .standard
    }

    /// Lifetime: the book gets a receipt, so it stays paid without the pass.
    /// Sent only when the account, read again first, still says unlimited.
    /// The export never waits for it, and a failure stays silent. The window
    /// may close meanwhile: then the receipt is only in the archive.
    private func unlockInBackground(_ placed: [PhotoFingerprint]) {
        guard !placed.isEmpty else { return }
        let credits = credits
        let undoManager = undoManager()
        Task { @MainActor [weak document, weak undoManager] in
            guard let record = try? await credits.unlockWithLifetime(placed: placed) else { return }
            document?.addUnlock(record, undoManager: undoManager)
        }
    }

    private func noteProgress(_ value: Double) {
        if case .exporting = phase { phase = .exporting(value) }
    }

    private func handle(_ error: Error) {
        switch error {
        case PDFExportError.cancelled:
            phase = .choosingDestination
        case PDFExportError.imageFetchFailed(let ids):
            phase = .failed(message: failedFetchMessage(for: ids), retryIDs: ids)
        case PDFExportError.preflightBlocked(let blocked):
            issues = blocked
            phase = .preflight
        default:
            phase = .failed(message: error.localizedDescription, retryIDs: [])
        }
    }

    /// "Couldn't load 2 photos: IMG_0012, IMG_0288" — IDs double as display
    /// names (PhotoKit local identifiers / file names from import).
    private func failedFetchMessage(for ids: [PhotoID]) -> String {
        let names = ids.map(\.rawValue).joined(separator: ", ")
        let count = ids.count == 1 ? "1 photo" : "\(ids.count) photos"
        return "Couldn't load \(count): \(names). Check iCloud connectivity and retry — finished downloads are kept."
    }
}

private let exportLog = Logger(subsystem: "com.graphicMeat.PhotoBooks", category: "export")

private extension BookEntitlement {
    /// Exports without sponsor pages.
    var isClean: Bool {
        switch self {
        case .unlocked, .unlimited: true
        case .locked: false
        }
    }
}
