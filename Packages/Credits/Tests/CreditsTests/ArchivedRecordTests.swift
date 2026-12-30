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

        #expect(account.archivedRecords(covering: placed).isEmpty)
        let record = try await account.unlock(placed: placed)

        #expect(account.archivedRecords(covering: placed) == [record])
        #expect(account.archivedRecords(covering: placed + photos(4, "q")) == [record], "a few new photos still match")
        #expect(account.archivedRecords(covering: photos(10, "q")).isEmpty, "another book")
        #expect(account.archivedRecords(covering: []).isEmpty)
    }

    @Test func ownRecordsCoverOnlyWithAReceiptThatVerifies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArchivedRecordTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeCreditsServer()
        let account = CreditsAccount(
            api: server, storefront: FakeStorefront(server: server, kind: .appStore), wallets: InMemoryWalletStore(),
            archive: UnlockArchive(directory: root.appendingPathComponent("archive")),
            verifier: ReceiptVerifier(publicKey: FakeCreditsServer.testPublicKey, accepted: [.production]),
            directory: root.appendingPathComponent("state"))
        await account.refresh()
        await server.credit(.books1, walletID: try #require(account.account?.walletID))
        let placed = photos(10)
        let record = try await account.unlock(placed: placed)
        let forged = UnlockRecord(receipt: "v1.forged.signature", baseline: placed)

        #expect(account.ownRecordsCover(placed, records: [record]))
        #expect(!account.ownRecordsCover(placed, records: [forged]))
        #expect(account.ownRecordsCover(placed, records: [forged, record]))
        #expect(!account.ownRecordsCover(photos(10, "q"), records: [record]), "another book")
        #expect(!account.ownRecordsCover([], records: [record]))
    }
}
