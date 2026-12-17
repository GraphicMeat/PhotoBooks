import Credits
import Foundation
import ModelLayer
import StoreKit

// MARK: - Page

/// A part of "Books and purchases" that opens below its button.
enum ProfilePanel: Hashable, Sendable {
    /// The pack list, from "Buy more".
    case packs
    /// App Store build: the link code for another device.
    case linkCode
    /// Sideload build: entering a link code.
    case enterLinkCode
    /// Sideload build: entering a recovery code.
    case recoveryCode
    /// Sideload build: asking for a new recovery code by email.
    case resendCode
}

/// A call the page runs. One at a time.
enum ProfileCall: Equatable, Sendable {
    case restore, createLinkCode, link, recover, resend
    case buy(BookPack)
}

/// A button of the page and its state.
enum ProfileAction: Equatable, Hashable, Sendable {
    case buyMore
    case restore
    case useOnAnotherDevice
    case enterRecoveryCode
    case enterLinkCode
    case emailRecoveryCode
    /// The main button inside the open panel: Join balances, Use this code,
    /// Send, or Create a new code.
    case submit
}

struct ProfileActionState: Equatable, Sendable {
    var action: ProfileAction
    var enabled = true
    /// Its call runs: progress instead of the label.
    var running = false
    /// Its panel is open.
    var isOpen = false
}

/// A short line in a panel after a call, with an icon that carries the
/// meaning together with the words.
struct ProfileNotice: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case info, warning, success }
    var tone: Tone
    var systemImage: String
    var text: String
}

/// The open book, as "This book" needs it.
struct ProfileBook: Equatable, Sendable {
    var entitlement: BookEntitlement
    /// Distinct photos placed in the book.
    var placed: Int
}

/// Everything "Books and purchases" shows, decided from the account, the
/// open book and the calls that run. The view only draws it.
struct ProfilePage: Equatable {
    enum Header: Equatable {
        case books(Int)
        case unlimited
        /// No balance read yet: the first refresh runs, or the server
        /// cannot be reached.
        case unknown
    }

    enum PaymentNote: Equatable {
        case onItsWay
        /// With "Contact us".
        case problem
    }

    struct HistoryRow: Equatable {
        var date: String
        var text: String
    }

    var header: Header
    /// Nil for lifetime: no "Buy more".
    var buyMore: ProfileActionState?
    var paymentNote: PaymentNote?
    /// "Offline. Updated 16 Dec, 18:40." while the server cannot be reached.
    var offline: String?
    /// Only with a book open.
    var thisBook: String?
    /// Newest first. Empty: "Nothing yet."
    var history: [HistoryRow]
    /// The footer's left side, in order. Done is always there and enabled.
    var footer: [ProfileActionState]
    var panel: ProfilePanel?

    func action(_ action: ProfileAction) -> ProfileActionState? {
        if buyMore?.action == action { return buyMore }
        return footer.first { $0.action == action }
    }

    /// - Parameters:
    ///   - refreshing: the refresh made when the page opened runs.
    ///   - now: for the history's dates, which show the year only when it
    ///     is not this year.
    static func make(account: Account?, updatedAt: Date?, isUnreachable: Bool, refreshing: Bool,
                     refreshError: CreditsError?, paymentPending: Bool, paymentProblem: Bool,
                     isBuyingElsewhere: Bool, mayChangeWallet: Bool = true, walletChanging: Bool = false,
                     storeKind: StoreKind, book: ProfileBook?,
                     call: ProfileCall?, panel: ProfilePanel?,
                     locale: Locale, timeZone: TimeZone, now: Date) -> ProfilePage {
        let header: Header
        if account?.unlimited != nil {
            header = .unlimited
        } else if let account {
            header = .books(account.booksLeft)
        } else {
            header = refreshing || isUnreachable ? .unknown : .books(0)
        }

        let walletRefused = storeKind == .direct && refreshError == .server("unauthorized")
        // As on the book step, no pack list while a payment is on its way or
        // refused, without the server, or with lifetime.
        let cannotBuy = header == .unlimited || paymentPending || paymentProblem || isUnreachable || walletRefused
        let shown = panel == .packs && cannotBuy ? nil : panel
        let buyMore: ProfileActionState? = header == .unlimited ? nil : {
            var running = false
            if case .buy = call { running = true }
            // The book step's rules: one purchase in the whole app, never while
            // a payment is on its way or refused, never without the server.
            // Nor while a call changes this device's wallet, from any page.
            let enabled = call == nil && !isBuyingElsewhere && !walletChanging && !cannotBuy
            return ProfileActionState(action: .buyMore, enabled: enabled, running: running, isOpen: shown == .packs)
        }()

        let paymentNote: PaymentNote? = paymentPending ? .onItsWay : (paymentProblem ? .problem : nil)

        var offline: String?
        if isUnreachable {
            offline = updatedAt.map {
                String(localized: "Offline. Updated \(Self.updatedFormat(locale: locale, timeZone: timeZone).format($0)).",
                       bundle: .module)
            } ?? String(localized: "Offline.", bundle: .module)
        }

        return ProfilePage(
            header: header, buyMore: buyMore, paymentNote: paymentNote, offline: offline,
            thisBook: book.map(Self.thisBook),
            history: Self.history(account?.history ?? [], locale: locale, timeZone: timeZone, now: now),
            footer: footer(storeKind: storeKind, call: call, panel: shown, mayChangeWallet: mayChangeWallet),
            panel: shown)
    }

    // MARK: Footer

    /// App Store build: Restore purchases, Use on another device, and never
    /// any code entry (App Store rule 3.1.1). Sideload build: the three
    /// code actions. Every button waits while a call runs.
    /// - Parameter mayChangeWallet: false while a purchase, an unlock or
    ///   another call that changes the wallet runs anywhere in the app:
    ///   Restore would be refused.
    private static func footer(storeKind: StoreKind, call: ProfileCall?, panel: ProfilePanel?,
                               mayChangeWallet: Bool) -> [ProfileActionState] {
        let free = call == nil
        switch storeKind {
        case .appStore:
            return [
                ProfileActionState(action: .restore, enabled: free && mayChangeWallet, running: call == .restore),
                ProfileActionState(action: .useOnAnotherDevice, enabled: free,
                                   running: call == .createLinkCode, isOpen: panel == .linkCode)
            ]
        case .direct:
            return [
                ProfileActionState(action: .enterRecoveryCode, enabled: free,
                                   running: call == .recover, isOpen: panel == .recoveryCode),
                ProfileActionState(action: .enterLinkCode, enabled: free,
                                   running: call == .link, isOpen: panel == .enterLinkCode),
                ProfileActionState(action: .emailRecoveryCode, enabled: free,
                                   running: call == .resend, isOpen: panel == .resendCode)
            ]
        }
    }

    // MARK: This book

    private static func thisBook(_ book: ProfileBook) -> String {
        switch book.entitlement {
        case .unlimited:
            String(localized: "Covered by lifetime.", bundle: .module)
        case .unlocked(let new):
            String(localized: "Paid. \(new) of \(book.placed) photos are new. Free to export until more than half are new.",
                   bundle: .module)
        case .locked(let new, let placed, wasPaid: true):
            String(localized: "\(new) of \(placed) photos are new since you paid for this book.", bundle: .module)
        case .locked:
            String(localized: "Not paid yet.", bundle: .module)
        }
    }

    // MARK: History

    static func history(_ entries: [Account.HistoryEntry], locale: Locale, timeZone: TimeZone,
                        now: Date) -> [HistoryRow] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let thisYear = calendar.component(.year, from: now)
        let short = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).day().month(.abbreviated)
        let long = short.year()
        return entries
            .sorted { $0.at > $1.at }
            .map { entry in
                let style = calendar.component(.year, from: entry.at) == thisYear ? short : long
                return HistoryRow(date: style.format(entry.at), text: historyText(entry))
            }
    }

    static func historyText(_ entry: Account.HistoryEntry) -> String {
        switch entry.type {
        case .bought:
            if entry.pack == .lifetime { return String(localized: "Bought lifetime", bundle: .module) }
            let count = entry.pack?.bookCount ?? entry.credits
            return String(localized: "Bought \(count) books", bundle: .module)
        case .used:
            // Lifetime unlocks a book for 0 credits.
            if entry.credits == 0 { return String(localized: "Exported a book", bundle: .module) }
            return String(localized: "Used \(entry.credits) for a book", bundle: .module)
        case .refunded:
            if entry.pack == .lifetime { return String(localized: "Refunded lifetime", bundle: .module) }
            let count = entry.pack?.bookCount ?? entry.credits
            return String(localized: "Refunded \(count) books", bundle: .module)
        }
    }

    static func updatedFormat(locale: Locale, timeZone: TimeZone) -> Date.FormatStyle {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .day().month(.abbreviated).hour().minute()
    }
}

// MARK: - Link code

/// The App Store build's link code as it shows at a given moment.
enum LinkCodeDisplay: Equatable {
    case none
    case active(code: String, remaining: String)
    /// Time is up: a button creates a new code.
    case expired
}

// MARK: - Calls

/// Runs the page's calls, one at a time, and keeps their results. Buying
/// goes through the book step's controller, with its rules.
@MainActor @Observable
final class ProfileModel {
    /// The server keeps a link code for 10 minutes. A device clock that is
    /// behind never shows more than that.
    static let linkCodeLifetime: TimeInterval = 10 * 60

    let credits: CreditsAccount
    let book: ExportModel?
    let storeKind: StoreKind
    /// The pack list and its purchases, shared with the book step.
    let purchases: BookStepController

    private(set) var panel: ProfilePanel?
    private(set) var call: ProfileCall?
    private(set) var refreshing = false
    /// The result of the last call, shown in its panel (or alone, after
    /// a restore).
    private(set) var notice: ProfileNotice?
    /// The recovery the user is asked to agree to. Holds the code's wallet
    /// until then; dropped with the code, the panel or the page.
    private(set) var pendingRecovery: CreditsAccount.RecoveryConfirmation?
    private(set) var copied = false
    private var linkCode: (code: String, expiresAt: Date)?

    var linkCodeText = ""
    var recoveryCodeText = "" {
        didSet { if recoveryCodeText != oldValue { pendingRecovery = nil } }
    }
    var emailText = ""

    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let copy: @MainActor (String, Date) -> Void

    /// - Parameter copy: puts a link code on the clipboard, until its expiry.
    init(credits: CreditsAccount, book: ExportModel?, storeKind: StoreKind,
         now: @escaping @MainActor () -> Date = Date.init,
         copy: @escaping @MainActor (String, Date) -> Void = { _, _ in }) {
        self.credits = credits
        self.book = book
        self.storeKind = storeKind
        self.now = now
        self.copy = copy
        purchases = BookStepController(services: BookStepController.Services(
            useCredit: { _ in nil },
            refresh: { await credits.refresh() },
            offers: { try await credits.offers() },
            buy: { pack in try await credits.buy(pack) != nil },
            account: { credits.account },
            updatedAt: { credits.updatedAt }))
    }

    /// The call that runs, this page's own or a purchase.
    private var running: ProfileCall? {
        if let call { return call }
        if case .buy(let pack) = purchases.busy { return .buy(pack) }
        return nil
    }

    func page(locale: Locale, timeZone: TimeZone) -> ProfilePage {
        ProfilePage.make(
            account: credits.account, updatedAt: credits.updatedAt, isUnreachable: credits.isUnreachable,
            refreshing: refreshing, refreshError: credits.refreshError,
            paymentPending: credits.paymentPending, paymentProblem: credits.paymentProblem != nil,
            isBuyingElsewhere: credits.isBuying && purchases.busy == nil,
            mayChangeWallet: credits.mayChangeWallet, walletChanging: credits.isChangingWallet, storeKind: storeKind,
            book: book.map { ProfileBook(entitlement: $0.entitlement, placed: Set($0.book.placedFingerprints.map(\.id)).count) },
            call: running, panel: panel, locale: locale, timeZone: timeZone, now: now())
    }

    /// The main button of the open panel.
    var submit: ProfileActionState? {
        let free = running == nil
        // Joining and recovering change this device's wallet: one such call,
        // purchase or unlock at a time in the whole app.
        let mayChange = free && credits.mayChangeWallet
        switch panel {
        case .enterLinkCode:
            return ProfileActionState(action: .submit, enabled: mayChange && !Self.trimmed(linkCodeText).isEmpty,
                                      running: call == .link)
        case .recoveryCode:
            return ProfileActionState(action: .submit, enabled: mayChange && !Self.trimmed(recoveryCodeText).isEmpty,
                                      running: call == .recover)
        case .resendCode:
            return ProfileActionState(action: .submit, enabled: free && Self.looksLikeEmail(emailText),
                                      running: call == .resend)
        case .linkCode:
            return ProfileActionState(action: .submit, enabled: free, running: call == .createLinkCode)
        case .packs, nil:
            return nil
        }
    }

    /// Opening the page refreshes the account. The sideload build opens
    /// on the recovery code when the server no longer knows this Mac.
    func appear() async {
        openRecoveryIfRefused()
        refreshing = true
        await credits.refresh()
        refreshing = false
        openRecoveryIfRefused()
    }

    private func openRecoveryIfRefused() {
        guard storeKind == .direct, panel == nil, call == nil,
              credits.refreshError == .server("unauthorized") else { return }
        panel = .recoveryCode
    }

    /// The panel's own button: opens it, or closes it when open.
    func toggle(_ panel: ProfilePanel) async {
        guard running == nil, Self.panels(storeKind).contains(panel) else { return }
        notice = nil
        pendingRecovery = nil
        copied = false
        guard self.panel != panel else {
            self.panel = nil
            return
        }
        self.panel = panel
        switch panel {
        case .packs:
            await purchases.loadOffers()
        case .linkCode:
            if linkCodeDisplay(at: now()) != .expired, linkCode != nil { return }
            await createLinkCode()
        case .enterLinkCode, .recoveryCode, .resendCode:
            break
        }
    }

    /// The panels each build may open. The App Store build never offers
    /// to enter a code.
    static func panels(_ storeKind: StoreKind) -> Set<ProfilePanel> {
        switch storeKind {
        case .appStore: [.packs, .linkCode]
        case .direct: [.packs, .enterLinkCode, .recoveryCode, .resendCode]
        }
    }

    // MARK: Purchases

    func buy(_ pack: BookPack) async {
        guard call == nil, panel == .packs else { return }
        let before = credits.account
        await purchases.buy(pack)
        // Paid and counted: the pack list has done its job.
        if let after = credits.account, after.unlimited != nil || after.booksLeft > (before?.booksLeft ?? 0) {
            panel = nil
        }
    }

    /// The pack list's failure line, as the book step shows it.
    var purchaseFailure: BookStepFailure? {
        purchases.visibleFailure(updatedAt: credits.updatedAt, callRunning: false)
    }

    // MARK: Restore (App Store build)

    func restore() async {
        guard storeKind == .appStore else { return }
        await run(.restore) {
            do {
                try await credits.restore()
                notice = ProfileNotice(tone: .success, systemImage: "checkmark.circle",
                                       text: String(localized: "Purchases restored.", bundle: .module))
            } catch StoreKitError.userCancelled {
                // Cancelled at the password prompt: nothing to say.
            } catch is CancellationError {
            } catch is CreditsBusy {
                // Another call runs; its button was disabled. Nothing happened.
            } catch {
                notice = Self.failure(error, otherwise: String(localized: "Couldn’t restore purchases. Try again in a moment.",
                                                                bundle: .module))
            }
        }
    }

    // MARK: Link code (App Store build)

    func createLinkCode() async {
        guard storeKind == .appStore else { return }
        await run(.createLinkCode) {
            linkCode = nil
            copied = false
            do {
                let created = try await credits.createLinkCode()
                // The server's expiry, never later than its lifetime from now.
                let latest = now().addingTimeInterval(Self.linkCodeLifetime)
                linkCode = (created.code, min(created.expiresAt, latest))
            } catch {
                notice = Self.failure(error, otherwise: String(localized: "Can’t create a code right now. Try again in a moment.",
                                                                bundle: .module))
            }
        }
    }

    func linkCodeDisplay(at date: Date) -> LinkCodeDisplay {
        guard let linkCode else { return .none }
        let left = linkCode.expiresAt.timeIntervalSince(date)
        guard left > 0 else { return .expired }
        let time = Duration.seconds(Int(left.rounded(.up))).formatted(.time(pattern: .minuteSecond))
        return .active(code: linkCode.code, remaining: String(localized: "\(time) left", bundle: .module))
    }

    func copyCode() {
        guard let linkCode, linkCode.expiresAt > now() else { return }
        copy(linkCode.code, linkCode.expiresAt)
        copied = true
    }

    // MARK: Link (sideload build)

    func join() async {
        let code = Self.trimmed(linkCodeText)
        guard storeKind == .direct, !code.isEmpty else { return }
        await run(.link) {
            let before = credits.account?.walletID
            do {
                try await credits.link(code: code)
                joined()
            } catch is CreditsBusy {
                // Another call runs; nothing was sent.
            } catch CreditsError.server("invalid_code") {
                // An earlier reply may have been lost after the server joined
                // the balances: then this wallet now has the other one's ID.
                await credits.refresh()
                if let before, let after = credits.account?.walletID, after != before {
                    joined()
                } else {
                    notice = Self.warning(String(localized: "This code doesn’t work. Create a new one on your other device.",
                                                 bundle: .module))
                }
            } catch {
                notice = Self.failure(error)
            }
        }
    }

    private func joined() {
        linkCodeText = ""
        notice = ProfileNotice(tone: .success, systemImage: "checkmark.circle",
                               text: String(localized: "Balances joined.", bundle: .module))
    }

    // MARK: Recovery (sideload build)

    func useRecoveryCode() async {
        let code = Self.trimmed(recoveryCodeText)
        guard storeKind == .direct, !code.isEmpty else { return }
        await run(.recover) {
            pendingRecovery = nil
            do {
                recovered(try await credits.recover(code: code))
            } catch is CreditsBusy {
                // Another call runs; nothing was sent.
            } catch CreditsError.server("invalid_code") {
                notice = Self.warning(String(localized: "This code doesn’t work. Check it and try again.", bundle: .module))
            } catch {
                notice = Self.failure(error)
            }
        }
    }

    /// The user agreed to leave this Mac's own books for the code's wallet:
    /// the wallet of the first call, asked again if this Mac changed since.
    func confirmRecovery() async {
        guard let asked = pendingRecovery, storeKind == .direct else { return }
        await run(.recover) {
            pendingRecovery = nil
            do {
                recovered(try credits.confirmRecovery(asked))
            } catch is CreditsBusy {
                // Another call runs: the question stays.
                pendingRecovery = asked
            } catch {
                notice = Self.failure(error)
            }
        }
    }

    /// "Keep this Mac's books".
    func cancelRecovery() {
        pendingRecovery = nil
    }

    /// The page went away: nothing of the code's wallet stays.
    func disappear() {
        pendingRecovery = nil
    }

    private func recovered(_ outcome: CreditsAccount.RecoveryOutcome) {
        switch outcome {
        case .recovered:
            recoveryCodeText = ""
            notice = ProfileNotice(tone: .success, systemImage: "checkmark.circle",
                                   text: String(localized: "Your books are back on this Mac.", bundle: .module))
        case .needsConfirmation(let asked):
            pendingRecovery = asked
        }
    }

    /// What this Mac may leave behind when the recovery code's wallet
    /// replaces it.
    var ownBalanceText: String? {
        switch pendingRecovery?.ownBalance {
        case nil:
            nil
        case .lifetime?:
            String(localized: "This Mac has lifetime of its own. To get it back later, you need its recovery code or a new link code.",
                   bundle: .module)
        case .books(let count)?:
            String(localized: "This Mac has \(count) books of its own. To get them back later, you need their recovery code or a new link code.",
                   bundle: .module)
        case .unknown?:
            String(localized: "This Mac may have books of its own. To get them back later, you need their recovery code or a new link code.",
                   bundle: .module)
        }
    }

    /// "Use the code anyway" is refused while another call runs.
    var mayConfirmRecovery: Bool {
        pendingRecovery != nil && running == nil && credits.mayChangeWallet
    }

    // MARK: New recovery code (sideload build)

    func sendRecoveryEmail() async {
        let email = Self.trimmed(emailText)
        guard storeKind == .direct, Self.looksLikeEmail(email) else { return }
        await run(.resend) {
            do {
                try await credits.resendRecoveryCode(email: email)
                // The same words whether or not the address is known.
                notice = ProfileNotice(tone: .info, systemImage: "envelope",
                                       text: String(localized: "If we know this address, a new code is on its way.",
                                                    bundle: .module))
            } catch CreditsError.server("bad_request") {
                notice = Self.warning(String(localized: "Check the email address.", bundle: .module))
            } catch {
                notice = Self.failure(error)
            }
        }
    }

    // MARK: Helpers

    private func run(_ call: ProfileCall, _ body: () async -> Void) async {
        guard running == nil else { return }
        self.call = call
        notice = nil
        defer { self.call = nil }
        await body()
    }

    private static func warning(_ text: String) -> ProfileNotice {
        ProfileNotice(tone: .warning, systemImage: "exclamationmark.circle", text: text)
    }

    /// No connection, too many tries, or anything else.
    private static func failure(_ error: Error, otherwise: String? = nil) -> ProfileNotice {
        switch error as? CreditsError {
        case .unreachable?, .server("not_configured")?:
            ProfileNotice(tone: .warning, systemImage: "wifi.slash",
                          text: String(localized: "Can’t connect. Try again in a moment.", bundle: .module))
        case .server("rate_limited")?:
            warning(String(localized: "Too many tries. Try again later.", bundle: .module))
        default:
            warning(otherwise ?? String(localized: "That didn’t work. Try again in a moment.", bundle: .module))
        }
    }

    static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func looksLikeEmail(_ text: String) -> Bool {
        let email = trimmed(text)
        guard let at = email.firstIndex(of: "@") else { return false }
        return at != email.startIndex && email.index(after: at) != email.endIndex && !email.contains(" ")
    }
}
