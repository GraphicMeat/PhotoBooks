import Foundation
import SwiftUI

extension EnvironmentValues {
    /// Which build this is: the App Store one sells through StoreKit, the
    /// sideload one through the website.
    @Entry public var storeKind: StoreKind = .appStore
    /// The app's credits lifecycle; nil in previews and tests.
    @Entry public var creditsLifecycle: CreditsLifecycle? = nil
}

/// When the app's one `CreditsAccount` talks to the server: at launch, when
/// the app becomes active or the export's book step opens (at most every 30
/// seconds), while that step waits for a payment, and after the
/// `photobooks://purchased` link. Owns the App Store build's single
/// transaction listener, however many windows are open.
@MainActor
public final class CreditsLifecycle {
    /// Pauses between the refreshes that wait for a website payment, since
    /// Stripe's message to the server can arrive after the browser.
    static let purchaseRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)]
    static let activeRefreshInterval: TimeInterval = 30

    public let account: CreditsAccount
    public let kind: StoreKind
    private let appStore: AppStoreStorefront?
    private let debug: Bool
    private let prepare: (@MainActor () async -> Void)?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async -> Void

    private var launchTask: Task<Void, Never>?
    private var environmentKnown: Bool
    private var lastRefresh: Date?
    /// The refreshes waiting for a website payment; one loop at a time.
    private(set) var waitingForPayment: Task<Void, Never>?
    /// The App Store listener's first pass, for tests.
    private(set) var listenerStart: Task<Void, Never>?

    /// - Parameters:
    ///   - appStore: The App Store build's storefront, also the account's.
    ///     Nil in the sideload build, which never touches StoreKit.
    ///   - prepare: Runs once at the start of `launch()` (debug fake server).
    public init(account: CreditsAccount, kind: StoreKind, appStore: AppStoreStorefront?,
                debug: Bool = KeychainWalletStore.isDebugBuild,
                prepare: (@MainActor () async -> Void)? = nil,
                now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.account = account
        self.kind = kind
        self.appStore = appStore
        self.debug = debug
        self.prepare = prepare
        self.now = now
        self.sleep = sleep
        // Only the App Store release build learns its environment later.
        environmentKnown = debug || appStore == nil
        account.accept(Self.acceptedEnvironments(kind: kind, debug: debug, appStore: nil))
    }

    /// Which receipts, passes and wallets a build accepts. Debug builds take
    /// both. The sideload release build takes production only. The App Store
    /// build follows `AppTransaction.environment`: sandbox for TestFlight and
    /// App Review, production otherwise and while it is unknown.
    public static func acceptedEnvironments(kind: StoreKind, debug: Bool,
                                            appStore environment: StoreEnvironment?) -> Set<CreditsEnvironment> {
        if debug { return [.production, .sandbox] }
        switch kind {
        case .direct: return [.production]
        case .appStore: return environment == .sandbox ? [.sandbox] : [.production]
        }
    }

    /// Once per app, however many windows call it: learns the environment,
    /// starts the App Store listener and refreshes.
    public func launch() async {
        if let launchTask { return await launchTask.value }
        let task = Task {
            // Caught from now on; handled once the environment is known.
            appStore?.listenForUpdates()
            await prepare?()
            await learnEnvironment()
            if let appStore { listenerStart = appStore.start(account: account) }
            await refresh()
        }
        launchTask = task
        await task.value
    }

    /// The app became active: refreshes unless the last refresh was less
    /// than 30 seconds ago.
    public func becameActive() async {
        await launch()
        if let lastRefresh, now().timeIntervalSince(lastRefresh) < Self.activeRefreshInterval { return }
        await refresh()
    }

    /// The export's book step is on screen, for as long as the caller's
    /// task runs. Refreshes now unless the last refresh was less than 30
    /// seconds ago (a refresh also sends unfinished App Store transactions
    /// again). While a payment is on its way, of either store, it refreshes
    /// again after each of `purchaseRetryDelays`, the last one repeating,
    /// until the payment arrives or the task is cancelled because the step
    /// went away.
    public func followBookStep() async {
        await becameActive()
        var tries = 0
        while account.paymentPending, !Task.isCancelled {
            await sleep(Self.purchaseRetryDelays[min(tries, Self.purchaseRetryDelays.count - 1)])
            tries += 1
            guard !Task.isCancelled, account.paymentPending else { return }
            await refresh()
        }
    }

    /// `photobooks://purchased`, where the website's checkout returns.
    /// Nothing else in the link is read. Returns whether it was that link.
    @discardableResult
    public func open(_ url: URL) async -> Bool {
        guard url.scheme == "photobooks", url.host() == "purchased" else { return false }
        await launch()
        lastRefresh = now()
        if await account.purchasedLinkOpened() { waitForPayment() }
        return true
    }

    private func refresh() async {
        lastRefresh = now()
        await learnEnvironment()
        await account.refresh()
    }

    /// The App Store release build asks `AppTransaction` where it runs,
    /// again at each refresh until it knows.
    private func learnEnvironment() async {
        guard !environmentKnown, let appStore else { return }
        guard let environment = await appStore.environment() else { return }
        environmentKnown = true
        account.accept(Self.acceptedEnvironments(kind: kind, debug: debug, appStore: environment))
    }

    private func waitForPayment() {
        guard waitingForPayment == nil else { return }
        waitingForPayment = Task {
            defer { waitingForPayment = nil }
            for delay in Self.purchaseRetryDelays {
                await sleep(delay)
                guard account.paymentPending else { return }
                lastRefresh = now()
                await account.refresh()
                guard account.paymentPending else { return }
            }
        }
    }
}
