import AppSupport
import Credits
import ModelLayer
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Opens "Books and purchases" over a window. Equal while it belongs to
/// the same window in the same state, so views that read it are not
/// redrawn for nothing.
public struct OpenProfileAction: Equatable {
    private let id: AnyHashable
    private let open: @MainActor () -> Void
    /// The page is open over this window now.
    public let isPresented: Bool

    public init(id: AnyHashable, isPresented: Bool = false, _ open: @escaping @MainActor () -> Void) {
        self.id = id
        self.isPresented = isPresented
        self.open = open
    }

    @MainActor public func callAsFunction() {
        guard !isPresented else { return }
        open()
    }

    public static func == (lhs: OpenProfileAction, rhs: OpenProfileAction) -> Bool {
        lhs.id == rhs.id && lhs.isPresented == rhs.isPresented
    }
}

extension EnvironmentValues {
    /// Opens "Books and purchases" over this window; nil where it cannot open.
    @Entry public var openProfile: OpenProfileAction?
}

extension FocusedValues {
    /// The focused window's way to open "Books and purchases", for the app menu.
    @Entry public var openProfile: OpenProfileAction?
    /// True while an editor sheet (text, crop, relink, preset) covers the
    /// focused window: the page would open behind it, or only once it
    /// closes, so the menu item is disabled.
    @Entry public var editorSheetOpen: Bool?
}

// MARK: - Live page

/// "Books and purchases": books left, buying more, the history, and joining
/// or recovering a balance. Opens as a sheet; Done dismisses it.
public struct ProfileView: View {
    /// The Mac window that shows the page when no document window is open.
    public static let windowID = "books-and-purchases"

    let credits: CreditsAccount
    let book: ExportModel?

    @Environment(\.storeKind) private var storeKind
    @Environment(\.dismiss) private var dismiss
    /// Made once, when the page appears.
    @State private var model: ProfileModel?

    /// - Parameter book: The open book, for "This book"; nil without one.
    public init(credits: CreditsAccount, book: ExportModel?) {
        self.credits = credits
        self.book = book
    }

    public var body: some View {
        Group {
            if let model {
                ProfileScreen(model: model, done: { dismiss() })
                    .task { await model.appear() }
            } else {
                Color.clear
            }
        }
        .onAppear {
            if model == nil {
                model = ProfileModel(credits: credits, book: book, storeKind: storeKind, copy: Clipboard.copy)
            }
        }
        // A recovery not agreed to is forgotten with the page.
        .onDisappear { model?.disappear() }
        #if os(macOS)
        .frame(minWidth: 680, idealWidth: 700, minHeight: 600, idealHeight: 720)
        #endif
    }
}

/// The App Store build's link code on the clipboard.
enum Clipboard {
    @MainActor static func copy(_ text: String, until expiry: Date) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        // Gone from the clipboard when the code stops working.
        UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.expirationDate: expiry])
        #endif
    }
}

// MARK: - Menu

/// "Books and Purchases…" in the Mac app menu: a sheet over the focused
/// window, or its own window when no document window is open.
public struct ProfileCommands: Commands {
    @FocusedValue(\.openProfile) private var openProfile
    @FocusedValue(\.editorSheetOpen) private var editorSheetOpen
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(String(localized: "Books and Purchases…", bundle: .module)) {
                if let openProfile {
                    openProfile()
                } else {
                    openWindow(id: ProfileView.windowID)
                }
            }
            // Never behind another sheet, and never queued until it closes.
            .disabled(editorSheetOpen == true || openProfile?.isPresented == true)
        }
    }
}

// MARK: - Screen

/// The page drawn from `ProfileModel`.
struct ProfileScreen: View {
    let model: ProfileModel
    let done: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @ScaledMetric(relativeTo: .largeTitle) private var figureSize: CGFloat = 52
    @ScaledMetric(relativeTo: .body) private var dateWidth: CGFloat = 84

    /// Initial focus rests on Done, so no button looks preselected. A code
    /// field takes it when its panel opens.
    private enum Focus: Hashable { case done, field(ProfilePanel) }
    @FocusState private var focus: Focus?

    var body: some View {
        let page = model.page(locale: locale, timeZone: timeZone)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Books and purchases", bundle: .module)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 20)
            ScrollView {
                content(page)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            Divider().padding(.top, 16)
            footer(page)
                .padding(.top, 16)
        }
        .padding(24)
        .defaultFocus($focus, .done)
    }

    private func content(_ page: ProfilePage) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            balance(page)
            if let offline = page.offline { offlineLine(offline) }
            if let thisBook = page.thisBook { thisBookSection(thisBook) }
            history(page.history)
            linkArea(page)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-page")
    }

    // MARK: Balance

    private func balance(_ page: ProfilePage) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    figure(page.header)
                    Spacer(minLength: 12)
                    buyMore(page.buyMore)
                }
                VStack(alignment: .leading, spacing: 12) {
                    figure(page.header)
                    buyMore(page.buyMore)
                }
            }
            paymentNote(page.paymentNote)
            if page.panel == .packs { packs(page) }
        }
    }

    @ViewBuilder
    private func figure(_ header: ProfilePage.Header) -> some View {
        switch header {
        case .books(let count):
            figure(Text(count, format: .number), caption: Text(verbatim: Self.caption(books: count)))
                .accessibilityLabel(Text("\(count) books left to export", bundle: .module))
        case .unknown:
            figure(Text(verbatim: "–"), caption: Text("books left to export", bundle: .module))
                .accessibilityLabel(Text("Not known yet", bundle: .module))
        case .unlimited:
            VStack(alignment: .leading, spacing: 4) {
                Text("Unlimited", bundle: .module)
                    .font(.system(size: figureSize * 0.7, weight: .bold, design: .rounded))
                Text("Lifetime covers every book", bundle: .module)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("profile-balance")
        }
    }

    /// The words beside the large number of books left, singular or plural
    /// as the language counts it.
    static func caption(books count: Int) -> String {
        String(localized: "Caption: \(count) books left to export", bundle: .module,
               comment: "Beside the large number of books left, which it does not repeat.")
    }

    /// The number large, its words beside it. Read as one by VoiceOver.
    private func figure(_ number: Text, caption: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            number
                .font(.system(size: figureSize, weight: .bold, design: .rounded))
                .monospacedDigit()
            caption
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile-balance")
    }

    @ViewBuilder
    private func buyMore(_ state: ProfileActionState?) -> some View {
        if let state {
            ProfileButton(state: state, title: String(localized: "Buy more", bundle: .module),
                          help: String(localized: "Show the packs you can buy", bundle: .module),
                          identifier: "profile-buy-more") {
                Task { await model.toggle(.packs) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    @ViewBuilder
    private func paymentNote(_ note: ProfilePage.PaymentNote?) -> some View {
        switch note {
        case .onItsWay?:
            BookStepNote(tone: .info, systemImage: "clock",
                         text: String(localized: "Your payment went through. Your books will appear here in a moment.", bundle: .module))
            paragraph(String(localized: "You can close this. We keep trying, and nothing is lost.", bundle: .module))
        case .problem?:
            BookStepNote(tone: .warning, systemImage: "exclamationmark.triangle",
                         text: String(localized: "You paid, but we couldn’t confirm it.", bundle: .module))
            paragraph(String(localized: "Contact us and we’ll sort it out. Don’t buy again.", bundle: .module))
            Link(String(localized: "Contact us", bundle: .module), destination: GraphicMeatBrand.feedbackEmailURL)
                .buttonStyle(.bordered)
                .help(Text("Write to us about your payment", bundle: .module))
                .accessibilityIdentifier("profile-contact-us")
        case nil:
            EmptyView()
        }
    }

    private func packs(_ page: ProfilePage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let failure = model.purchaseFailure {
                BookStepNote(tone: .warning, systemImage: failure == .unreachable ? "wifi.slash" : "exclamationmark.circle",
                             text: failure == .unreachable
                                ? String(localized: "Can’t connect. Try again in a moment.", bundle: .module)
                                : String(localized: "That didn’t work. Try again in a moment.", bundle: .module))
            }
            if model.purchases.showsOpenedPage(account: model.credits.account) {
                BookStepNote(tone: .info, systemImage: "safari",
                             text: String(localized: "Finish paying in your browser. Your books appear here afterwards.", bundle: .module))
            }
            PackList(offers: model.purchases.offers, storeKind: model.storeKind,
                     buying: model.purchases.busy.flatMap(Self.pack),
                     buyEnabled: model.call == nil && model.purchases.busy == nil
                        && (page.buyMore?.enabled ?? false),
                     identifierPrefix: "profile-buy-") { pack in
                Task { await model.buy(pack) }
            }
        }
    }

    private static func pack(_ busy: BookStepController.Busy) -> BookPack? {
        if case .buy(let pack) = busy { return pack }
        return nil
    }

    // MARK: Offline, this book, history

    private func offlineLine(_ text: String) -> some View {
        Label {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "wifi.slash")
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile-offline")
    }

    private func thisBookSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "This book", bundle: .module))
            paragraph(text)
                .accessibilityIdentifier("profile-this-book")
        }
    }

    private func history(_ rows: [ProfilePage.HistoryRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(String(localized: "History", bundle: .module))
            if rows.isEmpty {
                Text("Nothing yet.", bundle: .module)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 { Divider() }
                        historyRow(row)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-history")
    }

    private func historyRow(_ row: ProfilePage.HistoryRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: row.date)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: dateWidth, alignment: .leading)
            Text(verbatim: row.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Link area

    @ViewBuilder
    private func linkArea(_ page: ProfilePage) -> some View {
        switch page.panel {
        case .linkCode?:
            panel { linkCodePanel }
        case .enterLinkCode?:
            panel { enterLinkCodePanel }
        case .recoveryCode?:
            panel { recoveryPanel }
        case .resendCode?:
            panel { resendPanel }
        case .packs?, nil:
            // The result of a restore.
            if let notice = model.notice { noticeView(notice) }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-panel")
    }

    private func panelTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var panelNotice: some View {
        if let notice = model.notice { noticeView(notice) }
    }

    private func noticeView(_ notice: ProfileNotice) -> some View {
        BookStepNote(tone: Self.tone(notice.tone), systemImage: notice.systemImage, text: notice.text)
            .accessibilityIdentifier("profile-notice")
    }

    private static func tone(_ tone: ProfileNotice.Tone) -> BookStepNote.Tone {
        switch tone {
        case .info: .info
        case .warning: .warning
        case .success: .success
        }
    }

    private func submitButton(_ title: String, help: String, identifier: String,
                              action: @escaping () async -> Void) -> some View {
        ProfileButton(state: model.submit ?? ProfileActionState(action: .submit, enabled: false),
                      title: title, help: help, identifier: identifier) {
            Task { await action() }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
    }

    private func codeField(_ title: String, text: Binding<String>, panel: ProfilePanel, help: String,
                           identifier: String, submit: @escaping () async -> Void) -> some View {
        TextField(text: text) { Text(verbatim: title) }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters)
            #endif
            .focused($focus, equals: .field(panel))
            // Each field takes the focus when its panel opens. Set from the
            // field itself, one turn later: the field it replaces clears the
            // focus as it leaves.
            .onAppear { Task { @MainActor in focus = .field(panel) } }
            .onSubmit { Task { await submit() } }
            .accessibilityLabel(Text(verbatim: title))
            .help(Text(verbatim: help))
            .accessibilityIdentifier(identifier)
    }

    // App Store build only: a code to enter elsewhere, never a field.
    private var linkCodePanel: some View {
        Group {
            panelTitle(String(localized: "Use this balance on another device", bundle: .module))
            paragraph(String(localized: "Enter this code where PhotoBooks asks for a link code. It works once.", bundle: .module))
            // Leading, like the rest of the panel: a TimelineView centres
            // several views it is given.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 12) {
                    linkCode(model.linkCodeDisplay(at: context.date))
                }
            }
            panelNotice
        }
    }

    @ViewBuilder
    private func linkCode(_ display: LinkCodeDisplay) -> some View {
        switch display {
        case .active(let code, let remaining):
            Text(verbatim: code)
                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text("Link code \(code.map(String.init).joined(separator: " "))", bundle: .module))
                .accessibilityIdentifier("profile-link-code")
            HStack(spacing: 12) {
                Button {
                    model.copyCode()
                } label: {
                    Label(model.copied ? String(localized: "Copied", bundle: .module) : String(localized: "Copy", bundle: .module),
                          systemImage: model.copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .help(Text("Copy the code", bundle: .module))
                .accessibilityIdentifier("profile-copy-code")
                Text(verbatim: remaining)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("profile-link-code-time")
            }
        case .expired, .none:
            if model.call == .createLinkCode {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Creating a code", bundle: .module))
            } else {
                if display == .expired {
                    paragraph(String(localized: "This code has expired.", bundle: .module))
                        .foregroundStyle(.secondary)
                }
                submitButton(String(localized: "Create a new code", bundle: .module),
                             help: String(localized: "Create a code for another device", bundle: .module),
                             identifier: "profile-new-code") { await model.createLinkCode() }
            }
        }
    }

    // Sideload build only.
    private var enterLinkCodePanel: some View {
        @Bindable var model = model
        return Group {
            panelTitle(String(localized: "Enter link code", bundle: .module))
            paragraph(String(localized: "Open Books and purchases in the App Store version of PhotoBooks and create a code there. This joins both balances for good.", bundle: .module))
            codeField(String(localized: "Link code", bundle: .module), text: $model.linkCodeText, panel: .enterLinkCode,
                      help: String(localized: "Enter link code", bundle: .module),
                      identifier: "profile-link-code-field") { await model.join() }
            submitButton(String(localized: "Join balances", bundle: .module),
                         help: String(localized: "Join this balance with the other one, for good", bundle: .module),
                         identifier: "profile-join") { await model.join() }
            panelNotice
        }
    }

    // Sideload build only.
    private var recoveryPanel: some View {
        @Bindable var model = model
        return Group {
            panelTitle(String(localized: "Enter recovery code", bundle: .module))
            paragraph(String(localized: "You got it by email when you paid.", bundle: .module))
            codeField(String(localized: "Recovery code", bundle: .module), text: $model.recoveryCodeText, panel: .recoveryCode,
                      help: String(localized: "Enter your recovery code", bundle: .module),
                      identifier: "profile-recovery-code-field") { await model.useRecoveryCode() }
            if let own = model.ownBalanceText {
                BookStepNote(tone: .warning, systemImage: "exclamationmark.triangle", text: own)
                ownBalanceButtons
            } else {
                submitButton(String(localized: "Use this code", bundle: .module),
                             help: String(localized: "Use the balance of this recovery code on this Mac", bundle: .module),
                             identifier: "profile-use-recovery-code") { await model.useRecoveryCode() }
            }
            panelNotice
        }
    }

    private var ownBalanceButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { ownBalanceButtonRow }
            VStack(alignment: .leading, spacing: 8) { ownBalanceButtonRow }
        }
    }

    @ViewBuilder
    private var ownBalanceButtonRow: some View {
        Button(String(localized: "Keep this Mac’s books", bundle: .module)) { model.cancelRecovery() }
            .buttonStyle(.bordered)
            .help(Text("Don’t use the recovery code", bundle: .module))
            .accessibilityIdentifier("profile-recovery-keep")
        ProfileButton(state: model.submit ?? ProfileActionState(action: .submit, enabled: false),
                      title: String(localized: "Use the code anyway", bundle: .module),
                      help: String(localized: "Switch this Mac to the recovery code’s balance", bundle: .module),
                      identifier: "profile-recovery-confirm") {
            Task { await model.confirmRecovery() }
        }
        .buttonStyle(.bordered)
    }

    // Sideload build only.
    private var resendPanel: some View {
        @Bindable var model = model
        return Group {
            panelTitle(String(localized: "Email me a new recovery code", bundle: .module))
            paragraph(String(localized: "Enter the email address you used to pay.", bundle: .module))
            TextField(text: $model.emailText) { Text("Email address", bundle: .module) }
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textContentType(.emailAddress)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                #endif
                .focused($focus, equals: .field(.resendCode))
                .onAppear { Task { @MainActor in focus = .field(.resendCode) } }
                .onSubmit { Task { await model.sendRecoveryEmail() } }
                .help(Text("Enter the email address you used to pay.", bundle: .module))
                .accessibilityIdentifier("profile-email-field")
            submitButton(String(localized: "Send", bundle: .module),
                         help: String(localized: "Email a new recovery code to this address", bundle: .module),
                         identifier: "profile-send-code") { await model.sendRecoveryEmail() }
            Text("We send at most one code every 10 minutes, and 3 a day.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            panelNotice
        }
    }

    // MARK: Footer

    private func footer(_ page: ProfilePage) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                footerButtons(page)
                Spacer(minLength: 12)
                doneButton
            }
            VStack(alignment: .leading, spacing: 8) {
                footerButtons(page)
                doneButton
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // Large text: labels wrap instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func footerButtons(_ page: ProfilePage) -> some View {
        ForEach(page.footer, id: \.action) { state in
            let (title, help, identifier, panel) = Self.details(state.action)
            ProfileButton(state: state, title: title, help: help, identifier: identifier) {
                Task {
                    if let panel {
                        await model.toggle(panel)
                    } else {
                        await model.restore()
                    }
                }
            }
        }
    }

    private static func details(_ action: ProfileAction) -> (String, String, String, ProfilePanel?) {
        switch action {
        case .restore:
            (String(localized: "Restore purchases", bundle: .module),
             String(localized: "Get your purchases back from the App Store", bundle: .module),
             "profile-restore", nil)
        case .useOnAnotherDevice:
            (String(localized: "Use on another device", bundle: .module),
             String(localized: "Show a code that brings this balance to another device", bundle: .module),
             "profile-use-on-another-device", .linkCode)
        case .enterRecoveryCode:
            (String(localized: "Enter recovery code", bundle: .module),
             String(localized: "Use the recovery code from your purchase email", bundle: .module),
             "profile-enter-recovery-code", .recoveryCode)
        case .enterLinkCode:
            (String(localized: "Enter link code", bundle: .module),
             String(localized: "Join this balance with the App Store version’s", bundle: .module),
             "profile-enter-link-code", .enterLinkCode)
        case .emailRecoveryCode:
            (String(localized: "Email me a new recovery code", bundle: .module),
             String(localized: "Get a new recovery code by email", bundle: .module),
             "profile-email-recovery-code", .resendCode)
        case .buyMore, .submit:
            ("", "", "", nil)
        }
    }

    private var doneButton: some View {
        Button(String(localized: "Done", bundle: .module), action: done)
            .keyboardShortcut(.cancelAction)
            .focused($focus, equals: .done)
            .help(Text("Close Books and purchases", bundle: .module))
            .accessibilityIdentifier("profile-done")
    }
}

/// A button that shows progress in place of its label while its call runs.
private struct ProfileButton: View {
    let state: ProfileActionState
    let title: String
    let help: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .opacity(state.running ? 0 : 1)
                .overlay {
                    if state.running { ProgressView().controlSize(.small) }
                }
        }
        .disabled(!state.enabled)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(state.running ? Text("In progress", bundle: .module) : Text(verbatim: ""))
        .accessibilityAddTraits(state.isOpen ? .isSelected : [])
        .help(Text(verbatim: help))
        .accessibilityIdentifier(identifier)
    }
}
