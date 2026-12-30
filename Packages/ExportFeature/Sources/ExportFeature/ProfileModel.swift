import Credits
import Foundation
import ModelLayer
import StoreKit

// MARK: - Page

/// A part of "Books and purchases" that opens below its button.
enum ProfilePanel: Hashable, Sendable {
    /// The pack list, from "Buy more".
    case packs
    /// Sideload build: entering a recovery code.
    case recoveryCode
    /// Sideload build: asking for a new recovery code by email.
    case resendCode
}

/// A call the page runs. One at a time.
enum ProfileCall: Equatable, Sendable {
    case restore, recover, resend
    case buy(BookPack)
}

/// A button of the page and its state.
enum ProfileAction: Equatable, Hashable, Sendable {
    case buyMore
    case restore
    case enterRecoveryCode
    case emailRecoveryCode
    /// The main button inside the open panel: Use this code, or Send.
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

    /// App Store build: only Restore purchases. Its purchases belong to the
    /// Apple account, and no code is ever shown or entered (App Store rule
    /// 3.1.1). Sideload build: the two recovery code actions. Every button
    /// waits while a call runs.
    /// - Parameter mayChangeWallet: false while a purchase, an unlock or
    ///   another call that changes the wallet runs anywhere in the app:
    ///   Restore would be refused.
    private static func footer(storeKind: StoreKind, call: ProfileCall?, panel: ProfilePanel?,
                               mayChangeWallet: Bool) -> [ProfileActionState] {
        let free = call == nil
        switch storeKind {
        case .appStore:
            return [
                ProfileActionState(action: .restore, enabled: free && mayChangeWallet, running: call == .restore)
            ]
        case .direct:
            return [
                ProfileActionState(action: .enterRecoveryCode, enabled: free,
                                   running: call == .recover, isOpen: panel == .recoveryCode),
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
        case .locked(_, _, _, let paid, let needed) where paid > 0:
            String(localized: "Already paid: \(paid). Still needed: \(needed).", bundle: .module)
        case .locked(let new, let placed, wasPaid: true, _, _):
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
        // A book that costs several credits is one entry per credit, sent
        // right after each other: shown as one line.
        let merged = entries.sorted { $0.at > $1.at }.reduce(into: [Account.HistoryEntry]()) { rows, entry in
            if entry.type == .used, entry.credits > 0, let last = rows.last, last.type == .used, last.credits > 0,
               last.at.timeIntervalSince(entry.at) <= 10 {
                rows[rows.count - 1].credits += entry.credits
                rows[rows.count - 1].at = entry.at
            } else {
                rows.append(entry)
            }
        }
        return merged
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

// MARK: - Calls

/// Runs the page's calls, one at a time, and keeps their results. Buying
/// goes through the book step's controller, with its rules.
@MainActor @Observable
final class ProfileModel {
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

    var recoveryCodeText = "" {
        didSet { if recoveryCodeText != oldValue { pendingRecovery = nil } }
    }
    var emailText = ""

    /// Seconds until another code may be asked for; 0 when Send works.
    private(set) var resendWait = 0
    static let resendPause = 30

    @ObservationIgnored private let now: @MainActor () -> Date
    /// Waits one second of the countdown.
    @ObservationIgnored private let second: @MainActor () async -> Void

    init(credits: CreditsAccount, book: ExportModel?, storeKind: StoreKind,
         now: @escaping @MainActor () -> Date = Date.init,
         second: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .seconds(1)) }) {
        self.credits = credits
        self.second = second
        self.book = book
        self.storeKind = storeKind
        self.now = now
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
        // Recovering changes this device's wallet: one such call,
        // purchase or unlock at a time in the whole app.
        let mayChange = free && credits.mayChangeWallet
        switch panel {
        case .recoveryCode:
            return ProfileActionState(action: .submit, enabled: mayChange && !Self.trimmed(recoveryCodeText).isEmpty,
                                      running: call == .recover)
        case .resendCode:
            return ProfileActionState(action: .submit, enabled: free && resendWait == 0 && Self.looksLikeEmail(emailText),
                                      running: call == .resend)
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
        guard self.panel != panel else {
            self.panel = nil
            return
        }
        self.panel = panel
        if panel == .packs { await purchases.loadOffers() }
    }

    /// The panels each build may open. The App Store build never offers
    /// to enter a code.
    static func panels(_ storeKind: StoreKind) -> Set<ProfilePanel> {
        switch storeKind {
        case .appStore: [.packs]
        case .direct: [.packs, .recoveryCode, .resendCode]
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
            String(localized: "This Mac has lifetime of its own. To get it back later, you need the recovery code from its purchase email.",
                   bundle: .module)
        case .books(let count)?:
            String(localized: "This Mac has \(count) books of its own. To get them back later, you need the recovery code from their purchase email.",
                   bundle: .module)
        case .unknown?:
            String(localized: "This Mac may have books of its own. To get them back later, you need the recovery code from their purchase email.",
                   bundle: .module)
        }
    }

    // MARK: New recovery code (sideload build)

    func sendRecoveryEmail() async {
        let email = Self.trimmed(emailText)
        guard storeKind == .direct, resendWait == 0, Self.looksLikeEmail(email) else { return }
        await run(.resend) {
            do {
                try await credits.resendRecoveryCode(email: email)
                pauseResend()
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

    /// The mail needs a moment to arrive: no second one right away.
    private func pauseResend() {
        resendWait = Self.resendPause
        Task { [weak self, second] in
            while let left = self?.resendWait, left > 0 {
                await second()
                self?.resendWait = left - 1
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
