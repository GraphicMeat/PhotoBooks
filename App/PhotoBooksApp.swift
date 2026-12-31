import AppSupport
import Credits
import DocumentUI
import ExportFeature
import ModelLayer
import SwiftUI
#if SPARKLE
import Combine
import Sparkle
#endif

@main
struct PhotoBooksApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    #if !os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    init() {
        let credits = AppCredits.lifecycle
        #if os(macOS)
        AppDelegate.credits = credits
        #if DEBUG
        // -debugAppearance Dark|Light: one appearance for this run, for UI
        // test pictures. (-AppleInterfaceStyle as a launch argument no
        // longer changes it.)
        switch UserDefaults.standard.string(forKey: "debugAppearance") {
        case "Dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case "Light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
        #endif
        Task { await credits.launch() }
    }

    #if SPARKLE
    // Owns the Sparkle updater for the Developer ID build. `startingUpdater: true`
    // begins background checks immediately; Sparkle shows first-launch consent
    // before enabling automatic checks. Absent entirely from the App Store build.
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    var body: some Scene {
        DocumentGroup(newDocument: { BookDocument.makeNewDocument() }) { configuration in
            ContentView(document: configuration.document, credits: AppCredits.lifecycle.account)
                .environment(\.storeKind, AppCredits.lifecycle.kind)
                .environment(\.creditsLifecycle, AppCredits.lifecycle)
                #if os(macOS)
                .frame(minWidth: 800, minHeight: 600)
                #endif
        }
        .windowResizability(.contentMinSize)
        #if !os(macOS)
        // macOS: AppDelegate.applicationDidBecomeActive.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await AppCredits.lifecycle.becameActive() } }
        }
        #endif
        .commands {
            ExportCommands()
            #if os(macOS)
            ProfileCommands()
            #endif
            CommandGroup(after: .help) {
                Link("Graphic Meat Website", destination: GraphicMeatBrand.websiteURL)
            }
            #if SPARKLE
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }
            #endif
        }

        #if os(macOS)
        // "Books and Purchases…" with no document window to show a sheet in.
        Window(String(localized: "Books and Purchases"), id: ProfileView.windowID) {
            ProfileView(credits: AppCredits.lifecycle.account, book: nil)
                .focusRingsOnlyForKeyboard()
                .environment(\.storeKind, AppCredits.lifecycle.kind)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        #endif
    }
}

/// The app's one credits account and its lifecycle, shared by every window.
@MainActor
enum AppCredits {
    static let lifecycle = make()

    private static func make() -> CreditsLifecycle {
        #if SPARKLE
        let kind = StoreKind.direct
        #else
        let kind = StoreKind.appStore
        #endif
        let debug = KeychainWalletStore.isDebugBuild
        var api: any CreditsAPI = HTTPCreditsAPI(store: kind)
        var wallets: any WalletStoring = KeychainWalletStore(store: kind)
        var publicKey = ReceiptVerifier.productionPublicKey
        var directory = URL.applicationSupportDirectory.appending(path: "Credits", directoryHint: .isDirectory)
        var prepare: (@MainActor () async -> Void)?
        #if !SPARKLE
        var transactions: any AppStoreTransactions = StoreKitTransactions()
        #endif

        #if DEBUG
        // -creditsFakeServer YES: an in-memory server signing with the public
        // test key, wallets in memory, state in a fresh temporary folder.
        // -creditsFakeOffline YES: that server is unreachable.
        // -creditsFakeOffline atPurchase: it becomes unreachable when a
        // purchase starts, so StoreKit takes the payment but its transaction
        // cannot be sent.
        // -creditsFakeUnlimited YES: the wallet starts with a lifetime pass.
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "creditsFakeServer") {
            let server = FakeCreditsServer()
            let memory = InMemoryWalletStore()
            api = server
            wallets = memory
            publicKey = FakeCreditsServer.testPublicKey
            directory = FileManager.default.temporaryDirectory
                .appending(path: "PhotoBooksCredits-\(UUID().uuidString)", directoryHint: .isDirectory)
            let offlineMode = FakeOffline(defaults.string(forKey: "creditsFakeOffline"))
            #if !SPARKLE
            if offlineMode == .atPurchase {
                transactions = OfflineAtPurchase(base: transactions, server: server)
            }
            #endif
            let offline = offlineMode == .fromLaunch
            let unlimited = defaults.bool(forKey: "creditsFakeUnlimited")
            prepare = {
                if unlimited, let grant = try? await server.createWallet() {
                    await server.setUnlimited(.lifetime, walletID: grant.walletID)
                    let pass = try? await server.account(secret: grant.secret).pass
                    try? memory.save(Wallet(walletID: grant.walletID, secret: grant.secret,
                                            environment: grant.environment, pass: pass))
                }
                if offline { await server.setOffline(true) }
            }
        }
        #endif

        let storefront: any Storefront
        let appStore: AppStoreStorefront?
        #if SPARKLE
        storefront = DirectStorefront(api: api) { url in
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
        appStore = nil
        #else
        let front = AppStoreStorefront(api: api, transactions: transactions)
        storefront = front
        appStore = front
        #endif

        // Receipts are shared by every build; pending unlocks and the cached
        // account belong to this build's wallet, so each build has its own
        // folder (both Mac builds share one container). Files an earlier
        // build of this branch left in `Credits` itself are never read.
        let account = CreditsAccount(
            api: api, storefront: storefront, wallets: wallets,
            archive: UnlockArchive(directory: directory.appending(path: "Receipts", directoryHint: .isDirectory)),
            verifier: ReceiptVerifier(
                publicKey: publicKey,
                accepted: CreditsLifecycle.acceptedEnvironments(kind: kind, debug: debug, appStore: nil)),
            directory: CreditsAccount.stateDirectory(in: directory, store: kind, debug: debug))
        return CreditsLifecycle(account: account, kind: kind, appStore: appStore, debug: debug, prepare: prepare)
    }
}

#if DEBUG
/// `-creditsFakeOffline`: YES (or any true value) from launch, `atPurchase`
/// when a purchase starts, otherwise off. Read once, so "atPurchase" never
/// goes through `UserDefaults.bool`.
private enum FakeOffline: Equatable {
    case off, fromLaunch, atPurchase

    init(_ value: String?) {
        switch value?.lowercased() {
        case "atpurchase": self = .atPurchase
        case "yes", "true", "1": self = .fromLaunch
        default: self = .off
        }
    }
}
#endif

#if DEBUG && !SPARKLE
/// StoreKit as it is, except that the fake server goes offline the moment a
/// purchase starts (`-creditsFakeOffline atPurchase`).
private struct OfflineAtPurchase: AppStoreTransactions {
    let base: any AppStoreTransactions
    let server: FakeCreditsServer

    func products(_ ids: [String]) async throws -> [StoreProduct] { try await base.products(ids) }

    func purchase(_ productID: String, appAccountToken: UUID) async throws -> StorePurchase {
        await server.setOffline(true)
        return try await base.purchase(productID, appAccountToken: appAccountToken)
    }

    func appTransaction(refresh: Bool) async throws -> AppTransactionInfo {
        try await base.appTransaction(refresh: refresh)
    }

    func unfinished() async -> [StoreTransaction] { await base.unfinished() }
    func currentEntitlements() async -> [StoreTransaction] { await base.currentEntitlements() }
    func history() async -> [StoreTransaction] { await base.history() }
    func updates() -> AsyncStream<StoreTransaction> { base.updates() }
}
#endif

#if SPARKLE
/// Reflects `SPUUpdater.canCheckForUpdates` so the "Check for Updates…" menu
/// item disables itself while an update check is already in flight.
@MainActor
private final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

/// The "Check for Updates…" menu item, wired to the Sparkle updater.
private struct CheckForUpdatesView: View {
    @ObservedObject private var viewModel: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        self.viewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Button("Check for Updates…") {
            updater.checkForUpdates()
        }
        .disabled(!viewModel.canCheckForUpdates)
    }
}
#endif
