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
                #if os(macOS)
                .frame(minWidth: 800, minHeight: 600)
                #endif
                // The Developer ID build can't use in-app purchase, so the
                // export thank-you screen links to the donate page instead of
                // showing the StoreKit tip jar. App Store build: default .tipJar.
                #if SPARKLE
                .environment(\.supportOffer, .donate(URL(string: "https://graphicmeat.com/donate")!))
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
            CommandGroup(after: .help) {
                Link("Graphic Meat Website", destination: GraphicMeatBrand.websiteURL)
            }
            #if SPARKLE
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }
            #endif
        }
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
        var encode = AppStoreStorefront.signedTransaction
        #endif

        #if DEBUG
        // -creditsFakeServer YES: an in-memory server signing with the public
        // test key, wallets in memory, state in a fresh temporary folder.
        // -creditsFakeOffline YES: that server is unreachable.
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
            #if !SPARKLE
            // The local StoreKit file's transactions, in the fake's own format.
            encode = AppStoreStorefront.fakeServerFormat
            #endif
            let offline = defaults.bool(forKey: "creditsFakeOffline")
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
        let front = AppStoreStorefront(api: api, transactions: StoreKitTransactions(), encode: encode,
                                       tipProductIDs: Set(TipTier.allProductIDs),
                                       otherTransaction: { productID, revoked in
                                           await TipJar.recordFinishedElsewhere(productID: productID, revoked: revoked)
                                       })
        storefront = front
        appStore = front
        #endif

        let account = CreditsAccount(
            api: api, storefront: storefront, wallets: wallets,
            archive: UnlockArchive(directory: directory.appending(path: "Receipts", directoryHint: .isDirectory)),
            verifier: ReceiptVerifier(
                publicKey: publicKey,
                accepted: CreditsLifecycle.acceptedEnvironments(kind: kind, debug: debug, appStore: nil)),
            directory: directory)
        return CreditsLifecycle(account: account, kind: kind, appStore: appStore, debug: debug, prepare: prepare)
    }
}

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
