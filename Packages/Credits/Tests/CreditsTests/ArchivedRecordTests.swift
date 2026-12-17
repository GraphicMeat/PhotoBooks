import Foundation
import Testing
@testable import Credits

@MainActor
@Suite struct ArchivedRecordTests {
    private func photos(_ count: Int, _ prefix: String = "p") -> [PhotoFingerprint] {
        (0..<count).map {
            PhotoFingerprint(id: "\(prefix)\($0)", capturedAt: Int64(1_700_000_000_000 + $0 * 1000) + (prefix == "p" ? 0 : 500),
                             width: 4000, height: 3000)
        }
    }

    @Test func returnsTheArchivedReceiptThatCoversTheBook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchivedRecordTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeCreditsServer()
        let archive = UnlockArchive(directory: root.appendingPathComponent("archive"))
        let account = CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: .appStore), wallets: InMemoryWalletStore(),
            archive: archive,
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("state"))
        await account.refresh()
        await server.credit(.books1, walletID: try #require(account.account?.walletID))
        let placed = photos(10)

        #expect(account.archivedRecord(covering: placed) == nil)
        let record = try await account.unlock(placed: placed)

        #expect(account.archivedRecord(covering: placed) == record)
        #expect(account.archivedRecord(covering: placed + photos(4, "q")) == record, "a few new photos still match")
        #expect(account.archivedRecord(covering: photos(10, "q")) == nil, "another book")
        #expect(account.archivedRecord(covering: []) == nil)
    }
}
