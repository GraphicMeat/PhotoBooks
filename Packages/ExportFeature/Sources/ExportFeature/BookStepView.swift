import AppSupport
import Credits
import ModelLayer
import StoreKit
import SwiftUI

// MARK: - Calls

/// Runs the book step's calls, one at a time, and keeps what the screen
/// needs from them: which call runs, the packs, and the last failure.
@MainActor @Observable
final class BookStepController {
    enum Busy: Equatable {
        case credit, refresh
        case buy(BookPack)
    }

    enum Offers: Equatable {
        case loading
        case loaded([PackOffer])
        case unavailable
    }

    struct Services {
        /// Uses a credit and returns why it failed, or nil.
        var useCredit: @MainActor (UndoManager?) async -> CreditsError?
        var refresh: @MainActor () async -> Void
        var offers: @MainActor () async throws -> [PackOffer]
        /// Buys a pack; true when a payment page was opened (sideload). The
        /// page is already open when it returns.
        var buy: @MainActor (BookPack) async throws -> Bool
        /// The last account reply and when it was applied.
        var account: @MainActor () -> Account? = { nil }
        var updatedAt: @MainActor () -> Date? = { nil }

        static func live(model: ExportModel, credits: CreditsAccount) -> Services {
            Services(useCredit: { undoManager in
                         await model.useCredit(undoManager: undoManager)
                         return model.bookStepError
                     },
                     refresh: { await credits.refresh() },
                     offers: { try await credits.offers() },
                     buy: { pack in try await credits.buy(pack) != nil },
                     account: { credits.account },
                     updatedAt: { credits.updatedAt })
        }
    }

    private(set) var busy: Busy?
    private(set) var offers: Offers = .loading
    private(set) var failure: BookStepFailure?
    /// The account reply the failure was shown against.
    @ObservationIgnored private var failureReply: Date?
    /// A payment page was opened, and the balance it was opened against.
    private(set) var openedPage: PageBaseline?
    @ObservationIgnored private let services: Services

    struct PageBaseline: Equatable {
        var booksLeft: Int
        var hadLifetime = false
    }

    init(services: Services) {
        self.services = services
    }

    func loadOffers() async {
        if case .loaded = offers { return }
        offers = .loading
        do {
            let loaded = try await services.offers()
            offers = loaded.isEmpty ? .unavailable : .loaded(loaded)
        } catch {
            offers = .unavailable
        }
    }

    /// The failure, unless a newer account reply arrived since, for
    /// example a refresh when the app became active.
    func visibleFailure(updatedAt: Date?, callRunning: Bool) -> BookStepFailure? {
        guard let failure else { return nil }
        if busy == nil, !callRunning, updatedAt != failureReply { return nil }
        return failure
    }

    /// The "Finish paying in your browser" note: until a reply shows more
    /// credits or lifetime.
    func showsOpenedPage(account: Account?) -> Bool {
        guard let openedPage else { return false }
        guard let account else { return true }
        return (account.unlimited == nil || openedPage.hadLifetime) && account.booksLeft <= openedPage.booksLeft
    }

    private func fail(_ failure: BookStepFailure) {
        self.failure = failure
        failureReply = services.updatedAt()
    }

    /// The state on screen when the credit button was pressed. While this
    /// step's own call runs, the screen keeps it.
    private(set) var pressedKind: BookStepState.Kind?

    func useCredit(undoManager: UndoManager?, storeKind: StoreKind, shown: BookStepState.Kind? = nil) async {
        guard busy == nil else { return }
        busy = .credit
        pressedKind = shown
        defer {
            busy = nil
            pressedKind = nil
        }
        failure = nil
        switch await services.useCredit(undoManager) {
        case nil:
            break
        case .unreachable?:
            fail(.unreachable)
        case .server("no_credits")?:
            // The balance shown was old: the refreshed one shows the packs.
            await services.refresh()
        case .server("unauthorized")? where storeKind == .direct:
            // This Mac's wallet is not known: the refresh shows the
            // recovery-code state. The App Store build renews its wallet by
            // itself, so an `unauthorized` there keeps the generic line.
            await services.refresh()
        default:
            fail(.other)
        }
    }

    /// Reads the account again, and the packs if they could not be loaded.
    func tryAgain() async {
        guard busy == nil else { return }
        busy = .refresh
        defer { busy = nil }
        failure = nil
        await services.refresh()
        if offers == .unavailable { await loadOffers() }
    }

    func buy(_ pack: BookPack) async {
        guard busy == nil else { return }
        busy = .buy(pack)
        defer { busy = nil }
        failure = nil
        openedPage = nil
        do {
            if try await services.buy(pack) {
                openedPage = PageBaseline(booksLeft: services.account()?.booksLeft ?? 0,
                                          hadLifetime: services.account()?.unlimited != nil)
            }
        } catch CreditsError.unreachable {
            fail(.unreachable)
        } catch StoreKitError.userCancelled {
            // Cancelled: nothing to say.
        } catch is CancellationError {
        } catch is CreditsBusy {
            // A wallet call from "Books and purchases" runs: nothing was bought.
        } catch {
            fail(.other)
        }
    }
}

// MARK: - Live step

/// Makes the book step's controller once, when it is first needed.
@MainActor
final class BookStepControllerOwner {
    private var made: BookStepController?

    func controller(_ make: () -> BookStepController) -> BookStepController {
        if let made { return made }
        let controller = make()
        made = controller
        return controller
    }
}

/// The book step of the export flow: reads the book and the account, and
/// runs the calls.
struct BookStepView: View {
    let model: ExportModel
    let credits: CreditsAccount
    let tracker: ExportStepTracker
    let onOpenProfile: (() -> Void)?

    @Environment(\.storeKind) private var storeKind
    @Environment(\.creditsLifecycle) private var lifecycle
    @Environment(\.undoManager) private var undoManager
    /// Keeps one controller for the life of the step. The owner is cheap;
    /// the controller is made on the first body, so the first frame already
    /// shows the step (and the sheet's focus lands on Cancel).
    @State private var owner = BookStepControllerOwner()

    var body: some View {
        let controller = owner.controller {
            BookStepController(services: .live(model: model, credits: credits))
        }
        screen(controller)
            .task { await controller.loadOffers() }
            // Reads the balance when the step opens and, while a payment is
            // on its way, keeps trying until it arrives or the step closes.
            .task(id: credits.paymentPending) { await lifecycle?.followBookStep() }
    }

    private func screen(_ controller: BookStepController) -> some View {
        let state = BookStepState.current(model: model, credits: credits, storeKind: storeKind, controller: controller)
        return BookStepScreen(
            state: state,
            offers: controller.offers, storeKind: storeKind, busy: controller.busy,
            footer: .make(state: state, busy: controller.busy, isUsingCredit: model.isUsingCredit,
                          isBuyingElsewhere: credits.isBuying && controller.busy == nil,
                          walletChanging: credits.isChangingWallet,
                          canOpenProfile: onOpenProfile != nil),
            showsOpenedPage: controller.showsOpenedPage(account: credits.account),
            tracker: tracker,
            actions: actions(controller, shown: state.kind))
    }

    private func actions(_ controller: BookStepController, shown: BookStepState.Kind) -> BookStepScreen.Actions {
        let undoManager = undoManager
        let storeKind = storeKind
        return BookStepScreen.Actions(
            cancel: { model.dismissFlow() },
            back: { model.goBack() },
            continueExport: { model.continueFromBook() },
            useCredit: {
                Task { await controller.useCredit(undoManager: undoManager, storeKind: storeKind, shown: shown) }
            },
            tryAgain: { Task { await controller.tryAgain() } },
            buy: { pack in Task { await controller.buy(pack) } },
            openProfile: onOpenProfile)
    }
}

// MARK: - Screen

/// The book step drawn from its state alone, so every state can be shown
/// without an account.
struct BookStepScreen: View {
    struct Actions {
        var cancel: () -> Void
        var back: () -> Void
        var continueExport: () -> Void
        var useCredit: () -> Void
        var tryAgain: () -> Void
        var buy: (BookPack) -> Void
        /// Opens "Books and purchases". Buttons that need it show only when set.
        var openProfile: (() -> Void)?
    }

    let state: BookStepState
    let offers: BookStepController.Offers
    let storeKind: StoreKind
    /// Which call of this step runs: shows progress on its pack.
    let busy: BookStepController.Busy?
    let footer: BookStepFooter
    /// Sideload: a payment page was opened in the browser.
    let showsOpenedPage: Bool
    let tracker: ExportStepTracker
    let actions: Actions

    /// Initial focus rests on Cancel, so no button looks preselected.
    private enum Focus: Hashable { case cancel }
    @FocusState private var focus: Focus?

    var body: some View {
        ExportStepLayout(tracker: tracker, title: title, onBack: actions.back,
                         onOpenAccount: opensAccountFromFooter ? nil : actions.openProfile) {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("export-book-step")
        } actions: {
            footerButtons
        }
        .defaultFocus($focus, .cancel)
    }

    /// The recovery code state asks for the account in the footer already.
    private var opensAccountFromFooter: Bool {
        footer.buttons.contains { $0.role == .openProfile }
    }

    // MARK: Text

    private var title: String {
        switch state.kind {
        case .justUnlocked: String(localized: "This book is paid", bundle: .module)
        case .lifetime: String(localized: "Lifetime covers this book", bundle: .module)
        case .noPhotos, .hasCredits, .needsCredits(newBook: nil):
            String(localized: "Remove the sponsor pages", bundle: .module)
        case .newBook, .needsCredits(newBook: .some):
            String(localized: "This looks like a new book", bundle: .module)
        case .unreachable, .pricesUnavailable, .recoveryCodeNeeded:
            String(localized: "Can’t check your books", bundle: .module)
        case .unfinishedUnlock: String(localized: "Finish paying for this book", bundle: .module)
        case .paymentOnItsWay: String(localized: "Payment received", bundle: .module)
        case .paymentProblem: String(localized: "Your payment needs a check", bundle: .module)
        }
    }

    private var why: some View {
        paragraph(String(localized: "Free exports include sponsor pages. Pay once for this book to remove them, in every format.", bundle: .module))
    }

    private var again: some View {
        paragraph(String(localized: "Export it again for free until more than half its photos are new.", bundle: .module))
    }

    private func booksLeft(_ count: Int) -> String {
        String(localized: "You have \(count) books left.", bundle: .module)
    }

    /// Why this book costs more than one credit, before anything is paid.
    @ViewBuilder
    private var priceNotes: some View {
        let cost = state.cost
        if cost.price != .photoBook {
            BookStepNote(tone: .info, systemImage: "tag", text: cost.price == .customSize
                ? String(localized: "Custom size: this book uses \(cost.price.credits) credits instead of 1.", bundle: .module)
                : String(localized: "More than \(BookPrice.wordLimit) words: this book uses \(cost.price.credits) credits instead of 1.", bundle: .module))
            if cost.paid > 0 {
                paragraph(String(localized: "Already paid: \(cost.paid). Still needed: \(cost.needed).", bundle: .module))
            }
            if cost.hasLifetime { paragraph(PackList.lifetimeLimits) }
        }
    }

    private func newPhotos(_ photos: BookStepState.NewPhotos) -> BookStepNote {
        BookStepNote(tone: .warning, systemImage: "photo.on.rectangle",
                     text: String(localized: "\(photos.new) of \(photos.placed) photos are new since you paid for this book.", bundle: .module))
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            notes
            if state.showsFailure {
                BookStepNote(tone: .warning, systemImage: "exclamationmark.circle",
                             text: String(localized: "That didn’t work. Try again in a moment.", bundle: .module))
            }
            if case .needsCredits = state.kind {
                if showsOpenedPage {
                    BookStepNote(tone: .info, systemImage: "safari",
                                 text: String(localized: "Finish paying in your browser. Your books appear here afterwards.", bundle: .module))
                }
                packList
            }
        }
    }

    @ViewBuilder
    private var notes: some View {
        switch state.kind {
        case .justUnlocked(let left):
            BookStepNote(tone: .success, systemImage: "checkmark.circle",
                         text: String(localized: "No sponsor pages in this book, in any format.", bundle: .module))
            again
            if let left { paragraph(booksLeft(left)) }
        case .lifetime:
            BookStepNote(tone: .success, systemImage: "infinity",
                         text: String(localized: "Lifetime is active. No sponsor pages in this book.", bundle: .module))
            paragraph(String(localized: "You’ll see this once, after buying. Later exports skip this step.", bundle: .module))
        case .noPhotos:
            why
            paragraph(String(localized: "Add photos to the pages of this book first. Then you can remove the sponsor pages.", bundle: .module))
        case .hasCredits(let left):
            why
            again
            priceNotes
            BookStepNote(tone: .info, systemImage: "book.closed", text: booksLeft(left))
        case .newBook(let photos, let left) where state.cost.price != .photoBook:
            newPhotos(photos)
            priceNotes
            BookStepNote(tone: .info, systemImage: "book.closed", text: booksLeft(left))
        case .newBook(let photos, let left):
            newPhotos(photos)
            paragraph(String(localized: "Use another credit to remove the sponsor pages again. You have \(left) books left.", bundle: .module))
        case .needsCredits(let photos):
            if let photos {
                newPhotos(photos)
            } else {
                why
                // Said on the next screen, before a credit is used: with the
                // price notes the packs would start below the window.
                if state.cost.price == .photoBook { again }
            }
            priceNotes
            if state.cost.price != .photoBook {
                if state.cost.booksLeft > 0 { paragraph(booksLeft(state.cost.booksLeft)) }
                paragraph(String(localized: "1 book in a pack is 1 credit.", bundle: .module))
            }
        case .unreachable:
            BookStepNote(tone: .warning, systemImage: "wifi.slash",
                         text: String(localized: "Connect to the internet to use a credit.", bundle: .module))
            paragraph(String(localized: "Books you already paid for still export without sponsor pages.", bundle: .module))
        case .pricesUnavailable:
            BookStepNote(tone: .warning, systemImage: "wifi.slash",
                         text: String(localized: "Prices can’t be loaded right now.", bundle: .module))
        case .unfinishedUnlock:
            if state.showsInterruptedNote {
                BookStepNote(tone: .warning, systemImage: "arrow.clockwise",
                             text: String(localized: "The last try was interrupted.", bundle: .module))
            }
            priceNotes
            paragraph(state.cost.price == .photoBook
                ? String(localized: "Try again to finish it. This never uses a second credit.", bundle: .module)
                : String(localized: "Try again to finish it. No credit is used twice.", bundle: .module))
        case .paymentOnItsWay:
            BookStepNote(tone: .info, systemImage: "clock",
                         text: String(localized: "Your payment went through. Your books will appear here in a moment.", bundle: .module))
            paragraph(String(localized: "You can close this. We keep trying, and nothing is lost.", bundle: .module))
        case .paymentProblem:
            BookStepNote(tone: .warning, systemImage: "exclamationmark.triangle",
                         text: String(localized: "You paid, but we couldn’t confirm it.", bundle: .module))
            paragraph(String(localized: "Contact us and we’ll sort it out. Don’t buy again.", bundle: .module))
        case .recoveryCodeNeeded:
            BookStepNote(tone: .warning, systemImage: "key",
                         text: String(localized: "This Mac needs your recovery code.", bundle: .module))
            paragraph(String(localized: "You got it by email when you paid.", bundle: .module))
        }
    }

    // MARK: Packs

    private var packList: some View {
        PackList(offers: packs, storeKind: storeKind, buying: buyingPack, buyEnabled: footer.buyEnabled,
                 identifierPrefix: "export-buy-", buy: actions.buy)
    }

    /// Lifetime does not pay for a custom size or a text book.
    private var packs: BookStepController.Offers {
        guard state.cost.price != .photoBook, case .loaded(let all) = offers else { return offers }
        return .loaded(all.filter { $0.pack != .lifetime })
    }

    private var buyingPack: BookPack? {
        if case .buy(let pack) = busy { return pack }
        return nil
    }

    // MARK: Footer

    private var footerButtons: some View {
        ForEach(footer.buttons, id: \.role) { button in
            footerButton(button)
        }
    }

    @ViewBuilder
    private func footerButton(_ button: BookStepFooter.Button) -> some View {
        switch button.role {
        case .cancel:
            Button(String(localized: "Cancel", bundle: .module), role: .cancel, action: actions.cancel)
                .keyboardShortcut(.cancelAction)
                .focused($focus, equals: .cancel)
                .help(Text("Close without exporting", bundle: .module))
                .accessibilityIdentifier("export-book-cancel")
        case .contactUs:
            Link(String(localized: "Contact us", bundle: .module), destination: GraphicMeatBrand.feedbackEmailURL)
                .styled(button)
                .help(Text("Write to us about your payment", bundle: .module))
                .accessibilityIdentifier("export-contact-us")
        default:
            let (title, help, id, action) = details(button.role)
            Button(action: action) {
                Text(verbatim: title)
                    .opacity(button.running ? 0 : 1)
                    .overlay {
                        if button.running { ProgressView().controlSize(.small) }
                    }
            }
            .styled(button)
            .disabled(!button.enabled)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(button.running ? Text("In progress", bundle: .module) : Text(verbatim: ""))
            .help(Text(verbatim: help))
            .accessibilityIdentifier(id)
        }
    }

    private func details(_ role: BookStepFooter.Role) -> (title: String, help: String, id: String, action: () -> Void) {
        switch role {
        case .continueExport:
            (String(localized: "Continue", bundle: .module),
             String(localized: "Choose an export type and where to save it", bundle: .module),
             "export-book-continue", actions.continueExport)
        case .continueWithSponsorPages:
            (String(localized: "Continue with sponsor pages", bundle: .module),
             String(localized: "Export with sponsor pages", bundle: .module),
             "export-book-continue", actions.continueExport)
        case .useCredit:
            (state.cost.needed == 1
                ? String(localized: "Use 1 credit for this book", bundle: .module)
                : String(localized: "Use \(state.cost.needed) credits for this book", bundle: .module),
             String(localized: "Remove the sponsor pages from this book", bundle: .module),
             "export-use-credit", actions.useCredit)
        case .tryAgain:
            (String(localized: "Try again", bundle: .module),
             String(localized: "Check your books again", bundle: .module),
             "export-book-retry", actions.tryAgain)
        case .finishUnlock:
            (String(localized: "Try again", bundle: .module),
             String(localized: "Finish paying for this book", bundle: .module),
             "export-finish-unlock", actions.useCredit)
        case .openProfile:
            (String(localized: "Books and purchases", bundle: .module),
             String(localized: "Enter your recovery code", bundle: .module),
             "export-open-profile", actions.openProfile ?? {})
        case .cancel, .contactUs:
            ("", "", "", {})
        }
    }
}

private extension View {
    /// Prominent and default action as the footer decided.
    @ViewBuilder
    func styled(_ button: BookStepFooter.Button) -> some View {
        let styled = Group {
            if button.prominent {
                self.buttonStyle(.borderedProminent).tint(.blue)
            } else {
                self
            }
        }
        if button.isDefault {
            styled.keyboardShortcut(.defaultAction)
        } else {
            styled
        }
    }
}

// MARK: - Note

/// A short status line with an icon. The icon and the words carry the
/// meaning; the tint only supports them.
struct BookStepNote: View {
    enum Tone { case info, warning, success }

    let tone: Tone
    let systemImage: String
    let text: String

    private var tint: Color {
        switch tone {
        case .info: .accentColor
        case .warning: .orange
        case .success: .green
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
