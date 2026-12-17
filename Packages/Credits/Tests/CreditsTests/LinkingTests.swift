import Foundation
import Testing
@testable import Credits

/// Two devices on one fake server: an App Store one and a sideload one,
/// each with its own wallet store and folder.
@MainActor
private final class TwoDevices {
    let server = FakeCreditsServer()
    let appStoreWallets = InMemoryWalletStore()
    let directWallets = InMemoryWalletStore()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LinkingTests-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: root) }

    private func make(_ kind: StoreKind, wallets: InMemoryWalletStore) -> CreditsAccount {
        CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: kind), wallets: wallets,
            archive: UnlockArchive(directory: root.appendingPathComponent("\(kind.rawValue)-archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("\(kind.rawValue)-state"))
    }

    func appStore(books: Int) async throws -> CreditsAccount {
        let account = make(.appStore, wallets: appStoreWallets)
        await account.refresh()
        let id = try #require(account.account?.walletID)
        for _ in 0..<books { await server.credit(.books1, walletID: id) }
        await account.refresh()
        return account
    }

    /// A sideload wallet with `books` credits; nil books: no wallet yet.
    func direct(books: Int?) async throws -> CreditsAccount {
        if let books {
            let grant = try await server.createWallet()
            try directWallets.save(Wallet(walletID: grant.walletID, secret: grant.secret, environment: grant.environment))
            for _ in 0..<books { await server.credit(.books1, walletID: grant.walletID) }
        }
        let account = make(.direct, wallets: directWallets)
        await account.refresh()
        return account
    }
}

@MainActor
@Suite struct LinkingTests {
    // MARK: - Link codes

    @Test func aLinkCodeComesFromTheServerWithItsExpiry() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 1)
        let code = try await appStore.createLinkCode()
        #expect(!code.code.isEmpty)
        #expect(code.expiresAt > Date())
        #expect(await devices.server.count(.createLinkCode) == 1)
    }

    @Test func linkingShowsTheJoinedBalance() async throws {
        let devices = TwoDevices()
        let appStore = try await devices.appStore(books: 3)
        let direct = try await devices.direct(books: 2)
        let code = try await appStore.createLinkCode()

        try await direct.link(code: code.code)
        #expect(direct.account?.booksLeft == 5)
        #expect(direct.account?.walletID == appStore.account?.walletID)
        // The secret stays, the wallet ID follows the survivor.
        #expect(try devices.directWallets.wallet(in: .production)?.walletID == appStore.account?.walletID)

        await appStore.refresh()
        #expect(appStore.account?.booksLeft == 5)
    }

    @Test func aWrongLinkCodeChangesNothing() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let before = direct.account

        await #expect(throws: CreditsError.server("invalid_code")) {
            try await direct.link(code: "WRONG-CODE")
        }
        #expect(direct.account == before)
    }

    // MARK: - Recovery

    @Test func aRecoveryCodeBringsTheBalanceToAMacWithoutOne() async throws {
        let devices = TwoDevices()
        let paid = try await devices.server.createWallet()
        await devices.server.credit(.books3, walletID: paid.walletID)
        let code = await devices.server.recoveryCode(walletID: paid.walletID)
        let direct = try await devices.direct(books: nil)

        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 3)
        #expect(try devices.directWallets.wallet(in: .production)?.walletID == paid.walletID)
    }

    @Test func aRecoveryCodeEndsTheRefusedWallet() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let walletID = try #require(direct.account?.walletID)
        await devices.server.revokeSecrets(walletID: walletID)
        await direct.refresh()
        #expect(direct.refreshError == .server("unauthorized"))

        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.refreshError == nil)
        #expect(direct.account?.booksLeft == 2)
    }

    @Test func aWrongRecoveryCodeChangesNothing() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let before = direct.account
        let wallet = try devices.directWallets.wallet(in: .production)

        await #expect(throws: CreditsError.server("invalid_code")) {
            try await direct.recover(code: "nope")
        }
        #expect(direct.account == before)
        #expect(try devices.directWallets.wallet(in: .production) == wallet)
    }

    /// This Mac's own balance is never replaced without asking: the other
    /// wallet is only adopted once the caller confirms.
    @Test func anotherWalletAsksBeforeReplacingThisMacsBalance() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let ownWallet = try devices.directWallets.wallet(in: .production)
        let other = try await devices.server.createWallet()
        await devices.server.credit(.books10, walletID: other.walletID)
        let code = await devices.server.recoveryCode(walletID: other.walletID)

        let first = try await direct.recover(code: code)
        guard case .needsConfirmation(let own) = first else {
            Issue.record("expected a confirmation, got \(first)")
            return
        }
        #expect(own.booksLeft == 2)
        #expect(direct.account?.booksLeft == 2)
        #expect(try devices.directWallets.wallet(in: .production) == ownWallet)

        #expect(try await direct.recover(code: code, replacingOwnBalance: true) == .recovered)
        #expect(direct.account?.booksLeft == 10)
        // The old balance is still on the server, reachable with its own code.
        #expect(await devices.server.booksLeft(walletID: try #require(ownWallet).walletID) == 2)
    }

    @Test func theSameWalletNeverAsks() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 2)
        let walletID = try #require(direct.account?.walletID)
        let code = await devices.server.recoveryCode(walletID: walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 2)
    }

    @Test func anEmptyBalanceIsReplacedWithoutAsking() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: 0)
        let other = try await devices.server.createWallet()
        await devices.server.credit(.books1, walletID: other.walletID)
        let code = await devices.server.recoveryCode(walletID: other.walletID)
        #expect(try await direct.recover(code: code) == .recovered)
        #expect(direct.account?.booksLeft == 1)
    }

    @Test func resendingAlwaysSucceedsForAnyAddress() async throws {
        let devices = TwoDevices()
        let direct = try await devices.direct(books: nil)
        try await direct.resendRecoveryCode(email: "someone@example.com")
        try await direct.resendRecoveryCode(email: "nobody@example.com")
        #expect(await devices.server.count(.resendRecoveryCode) == 2)
    }
}
