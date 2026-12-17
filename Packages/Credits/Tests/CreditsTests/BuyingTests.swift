import Foundation
import Synchronization
import Testing
@testable import Credits

/// A storefront whose purchases wait until the test lets them finish.
private final class HeldStorefront: Storefront {
    private struct State {
        var buys: [BookPack] = []
        var waiting: [CheckedContinuation<Void, Never>] = []
        var failNext: Error?
    }

    let server: FakeCreditsServer
    private let fake: FakeStorefront
    private let state = Mutex(State())

    init(server: FakeCreditsServer) {
        self.server = server
        fake = FakeStorefront(server: server, kind: .appStore)
    }

    var kind: StoreKind { .appStore }
    var buys: [BookPack] { state.withLock { $0.buys } }
    var isHolding: Bool { state.withLock { !$0.waiting.isEmpty } }

    func failNext(_ error: Error) { state.withLock { $0.failNext = error } }

    func release() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    func offers() async throws -> [PackOffer] { try await fake.offers() }
    func obtainWallet() async throws -> WalletGrant { try await fake.obtainWallet() }

    func buy(_ pack: BookPack, wallet: Wallet) async throws -> BuyResult {
        state.withLock { $0.buys.append(pack) }
        await withCheckedContinuation { continuation in
            state.withLock { $0.waiting.append(continuation) }
        }
        if let error = state.withLock({ state -> Error? in
            defer { state.failNext = nil }
            return state.failNext
        }) { throw error }
        return try await fake.buy(pack, wallet: wallet)
    }
}

@MainActor
@Suite struct BuyingTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("BuyingTests-\(UUID().uuidString)")

    private func account(_ storefront: HeldStorefront) -> CreditsAccount {
        CreditsAccount(api: storefront.server, storefront: storefront, wallets: InMemoryWalletStore(),
                       archive: UnlockArchive(directory: root.appendingPathComponent("archive")),
                       verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
                       directory: root.appendingPathComponent("state"))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Every window shares the one account: a second purchase never starts
    /// while the first one runs.
    @Test func onlyOnePurchaseRunsAtATime() async throws {
        let front = HeldStorefront(server: FakeCreditsServer())
        let account = account(front)
        #expect(!account.isBuying)

        let first = Task { try await account.buy(.books3) }
        await waitUntil { front.isHolding }
        #expect(account.isBuying)
        #expect(try await account.buy(.books10) == nil)
        #expect(front.buys == [.books3])

        front.release()
        _ = try await first.value
        #expect(!account.isBuying)
        #expect(account.account?.booksLeft == 3)
    }

    @Test func aFailedPurchaseEndsBuying() async throws {
        let front = HeldStorefront(server: FakeCreditsServer())
        let account = account(front)
        front.failNext(CreditsError.unreachable)

        let buying = Task { try await account.buy(.books1) }
        await waitUntil { front.isHolding }
        front.release()
        await #expect(throws: CreditsError.unreachable) { try await buying.value }
        #expect(!account.isBuying)
    }

    @Test func offersComeFromTheStorefront() async throws {
        let front = HeldStorefront(server: FakeCreditsServer())
        let offers = try await account(front).offers()
        #expect(offers.map(\.pack) == BookPack.allCases)
    }
}
