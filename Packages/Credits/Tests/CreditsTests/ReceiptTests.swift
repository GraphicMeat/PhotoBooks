import CryptoKit
import Foundation
import Testing
import Credits

@Suite struct ReceiptTests {
    // Shared with the server's tests. The private key is the public test key,
    // never the production key.
    private struct Vector: Decodable {
        let publicKey: String
        let privateKeyDerBase64: String
        let fingerprints: [PhotoFingerprint]
        let digest: String
        let receipt: String
        let walletID: String
        let pass: String
    }
    private static let vector: Vector = {
        let url = Bundle.module.url(forResource: "photobooks-unlock-vector", withExtension: "json",
                                    subdirectory: "Fixtures")!
        return try! JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }()
    private var vector: Vector { Self.vector }

    private static let receiptContext = "photobooks-unlock-v1:"
    private static let passContext = "photobooks-lifetime-v1:"
    /// The vector pass's `exp`.
    private static let exp: Int64 = 1_800_092_000

    private var testKey: Data { Self.base64URLDecode(vector.publicKey) }
    private func verifier(_ accepted: Set<CreditsEnvironment> = [.production]) -> ReceiptVerifier {
        ReceiptVerifier(publicKey: testKey, accepted: accepted)
    }
    private var record: UnlockRecord { UnlockRecord(receipt: vector.receipt, baseline: vector.fingerprints) }

    // MARK: - Signing helpers

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ text: String) -> Data {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        return Data(base64Encoded: s)!
    }

    private var signingKey: Curve25519.Signing.PrivateKey {
        // PKCS#8 DER: the raw 32-byte seed is the tail.
        let der = Data(base64Encoded: vector.privateKeyDerBase64)!
        return try! Curve25519.Signing.PrivateKey(rawRepresentation: der.suffix(32))
    }

    private func token(_ payloadJSON: String, context: String) throws -> String {
        let payload = Self.base64URL(Data(payloadJSON.utf8))
        let signature = try signingKey.signature(for: Data((context + payload).utf8))
        return "v1.\(payload).\(Self.base64URL(signature))"
    }

    private func receipt(digest: String? = nil, env: String = "production", v: Int = 1,
                         context: String = receiptContext) throws -> String {
        try token(#"{"v":\#(v),"digest":"\#(digest ?? vector.digest)","env":"\#(env)","iat":1797500000}"#,
                  context: context)
    }

    private func pass(wallet: String? = nil, env: String = "production", exp: Int64 = exp, v: Int = 1,
                      context: String = passContext) throws -> String {
        try token(#"{"v":\#(v),"wallet":"\#(wallet ?? vector.walletID)","env":"\#(env)","exp":\#(exp)}"#,
                  context: context)
    }

    private var beforeExp: Date { Date(timeIntervalSince1970: TimeInterval(Self.exp - 1)) }

    @Test func theHelperSignsWithTheVectorKey() throws {
        #expect(signingKey.publicKey.rawRepresentation == testKey)
        // Positive controls: without these, every negative below could pass
        // only because the helper signs wrongly.
        #expect(verifier().isValid(UnlockRecord(receipt: try receipt(), baseline: vector.fingerprints)))
        #expect(verifier().passIsValid(try pass(), walletID: vector.walletID, now: beforeExp))
    }

    // MARK: - Receipts

    @Test func theVectorReceiptVerifiesWithTheTestKeyOnly() {
        #expect(verifier().isValid(record))
        #expect(!ReceiptVerifier(publicKey: ReceiptVerifier.productionPublicKey, accepted: [.production])
            .isValid(record))
    }

    @Test func theBaselineOrderDoesNotMatter() {
        #expect(verifier().isValid(UnlockRecord(receipt: vector.receipt, baseline: vector.fingerprints.reversed())))
    }

    @Test func oneChangedBaselinePhotoIsInvalid() {
        var baseline = vector.fingerprints
        baseline[0].width += 1
        #expect(!verifier().isValid(UnlockRecord(receipt: vector.receipt, baseline: baseline)))
        #expect(!verifier().isValid(UnlockRecord(receipt: vector.receipt, baseline: Array(baseline.dropFirst()))))
    }

    @Test func anEmptyBaselineIsNeverValid() throws {
        let signed = try receipt(digest: BookUnlockRule.digest(of: []))
        #expect(!verifier().isValid(UnlockRecord(receipt: signed, baseline: [])))
    }

    @Test func sandboxReceiptsNeedSandboxAccepted() throws {
        let sandbox = UnlockRecord(receipt: try receipt(env: "sandbox"), baseline: vector.fingerprints)
        #expect(!verifier([.production]).isValid(sandbox))
        #expect(verifier([.production, .sandbox]).isValid(sandbox))
        #expect(!verifier([.sandbox]).isValid(record))
        #expect(!verifier([]).isValid(record))
    }

    @Test func anotherVersionOrEnvironmentIsInvalid() throws {
        #expect(!verifier().isValid(UnlockRecord(receipt: try receipt(v: 2), baseline: vector.fingerprints)))
        #expect(!verifier().isValid(UnlockRecord(receipt: try receipt(env: "staging"), baseline: vector.fingerprints)))
    }

    @Test func aPassIsNotAReceiptNorTheReverse() throws {
        #expect(!verifier().isValid(UnlockRecord(receipt: vector.pass, baseline: vector.fingerprints)))
        #expect(!verifier().passIsValid(vector.receipt, walletID: vector.walletID, now: beforeExp))
        // The context alone decides: well-formed payloads signed under the other context.
        let receiptUnderPassContext = try receipt(context: Self.passContext)
        #expect(!verifier().isValid(UnlockRecord(receipt: receiptUnderPassContext, baseline: vector.fingerprints)))
        let passUnderReceiptContext = try pass(context: Self.receiptContext)
        #expect(!verifier().passIsValid(passUnderReceiptContext, walletID: vector.walletID, now: beforeExp))
    }

    @Test(arguments: [
        "",
        "v1",
        "v1..",
        "v1.e30.",
        "v2.eyJ2IjoxfQ.AAAA",
        "not a token",
    ])
    func malformedReceiptsAreInvalid(_ text: String) {
        #expect(!verifier().isValid(UnlockRecord(receipt: text, baseline: vector.fingerprints)))
        #expect(!verifier().passIsValid(text, walletID: vector.walletID, now: beforeExp))
    }

    @Test func alteredVectorTokensAreInvalid() {
        let parts = vector.receipt.split(separator: ".").map(String.init)
        let variants = [
            vector.receipt + ".x",
            vector.receipt + "=",
            parts[0] + "." + parts[1] + "=." + parts[2],
            parts[0] + "." + parts[1] + "." + parts[2] + "==",
            parts[0] + "." + parts[1] + "." + String(parts[2].dropLast(4)),
            parts[0] + "." + parts[1] + "." + parts[2].replacingOccurrences(of: "-", with: "+"),
            " " + vector.receipt,
            vector.receipt + "\n",
            "V1." + parts[1] + "." + parts[2],
            // Payload re-encoded with standard base64: same bytes, other text.
            parts[0] + "." + parts[1].replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
                + "." + parts[2],
        ]
        for variant in variants where variant != vector.receipt {
            #expect(!verifier().isValid(UnlockRecord(receipt: variant, baseline: vector.fingerprints)), "\(variant)")
        }
    }

    @Test func aTamperedPayloadIsInvalid() throws {
        let parts = vector.receipt.split(separator: ".").map(String.init)
        let forged = #"{"v":1,"digest":"\#(BookUnlockRule.digest(of: [vector.fingerprints[0]]))","env":"production","iat":1797500000}"#
        let tampered = "v1.\(Self.base64URL(Data(forged.utf8))).\(parts[2])"
        #expect(!verifier().isValid(UnlockRecord(receipt: tampered, baseline: [vector.fingerprints[0]])))
    }

    @Test func aSignedNonJSONPayloadIsInvalid() throws {
        let signed = try token("not json", context: Self.receiptContext)
        #expect(!verifier().isValid(UnlockRecord(receipt: signed, baseline: vector.fingerprints)))
        let array = try token("[1]", context: Self.passContext)
        #expect(!verifier().passIsValid(array, walletID: vector.walletID, now: beforeExp))
    }

    @Test func aKeyOfTheWrongSizeRejectsEverything() {
        #expect(!ReceiptVerifier(publicKey: Data(), accepted: [.production]).isValid(record))
        #expect(!ReceiptVerifier(publicKey: testKey + Data([0]), accepted: [.production])
            .passIsValid(vector.pass, walletID: vector.walletID, now: beforeExp))
    }

    @Test func theProductionKeyIsTheSupporterKey() {
        #expect(ReceiptVerifier.productionPublicKey == Self.base64URLDecode("xhFzt9erzKPyWXaYrHbCp2B9HGqPE5fAfkejm4BlQGY"))
        #expect(ReceiptVerifier.productionPublicKey.count == 32)
    }

    // MARK: - Passes

    @Test func theVectorPassVerifiesWithTheTestKeyOnly() {
        #expect(verifier().passIsValid(vector.pass, walletID: vector.walletID, now: beforeExp))
        #expect(!ReceiptVerifier(publicKey: ReceiptVerifier.productionPublicKey, accepted: [.production])
            .passIsValid(vector.pass, walletID: vector.walletID, now: beforeExp))
    }

    @Test func aPassIsValidOnlyBeforeItsExpiry() {
        let at = { (offset: Int64) in Date(timeIntervalSince1970: TimeInterval(Self.exp + offset)) }
        #expect(verifier().passIsValid(vector.pass, walletID: vector.walletID, now: at(-1)))
        #expect(!verifier().passIsValid(vector.pass, walletID: vector.walletID, now: at(0)))
        #expect(!verifier().passIsValid(vector.pass, walletID: vector.walletID, now: at(1)))
    }

    @Test func aPassForAnotherWalletIsInvalid() throws {
        #expect(!verifier().passIsValid(vector.pass, walletID: "00000000-0000-0000-0000-000000000000", now: beforeExp))
        #expect(!verifier().passIsValid(vector.pass, walletID: vector.walletID.uppercased(), now: beforeExp))
        #expect(!verifier().passIsValid(vector.pass, walletID: "", now: beforeExp))
    }

    @Test func sandboxAndOtherVersionPasses() throws {
        let sandbox = try pass(env: "sandbox")
        #expect(!verifier([.production]).passIsValid(sandbox, walletID: vector.walletID, now: beforeExp))
        #expect(verifier([.sandbox]).passIsValid(sandbox, walletID: vector.walletID, now: beforeExp))
        #expect(!verifier().passIsValid(try pass(v: 2), walletID: vector.walletID, now: beforeExp))
    }

    // MARK: - UnlockFile

    @Test func anUnlockFileRoundTrips() throws {
        let file = UnlockFile(records: [record])
        #expect(file.version == 1)
        #expect(try JSONDecoder().decode(UnlockFile.self, from: JSONEncoder().encode(file)) == file)
    }

    @Test func aNewerUnlockFileStillDecodesItsRecords() throws {
        let json = #"""
        {"version":2,"future":true,"records":[{"receipt":"\#(vector.receipt)","extra":1,
         "baseline":[{"id":"a","capturedAt":null,"width":1,"height":2}]}]}
        """#
        let file = try JSONDecoder().decode(UnlockFile.self, from: Data(json.utf8))
        #expect(file.version == 2)
        #expect(file.records == [UnlockRecord(receipt: vector.receipt,
                                              baseline: [PhotoFingerprint(id: "a", capturedAt: nil, width: 1, height: 2)])])
    }

    // MARK: - UnlockArchive

    private func withDirectory(_ body: (URL) throws -> Void) rethrows {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("Unlocks"))
    }

    @Test func aMissingDirectoryHasNoRecords() {
        withDirectory { dir in
            #expect(UnlockArchive(directory: dir).records().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
    }

    /// `<baseline digest>-<SHA-256 of the receipt text, lowercase hex>.json`.
    private func fileName(_ record: UnlockRecord) -> String {
        let hash = SHA256.hash(data: Data(record.receipt.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(BookUnlockRule.digest(of: record.baseline))-\(hash).json"
    }

    private func names(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    @Test func addedRecordsComeBackOnePerReceipt() throws {
        try withDirectory { dir in
            let archive = UnlockArchive(directory: dir)
            try archive.add(record)
            let other = UnlockRecord(receipt: "v1.other.x", baseline: [vector.fingerprints[0]])
            try archive.add(other)
            #expect(Set(archive.records()) == [record, other])
            #expect(archive.records() == UnlockArchive(directory: dir).records())
            #expect(try names(dir) == [fileName(record), fileName(other)].sorted())
        }
    }

    @Test(arguments: [true, false])
    func anotherReceiptForTheSameBookKeepsBoth(goodFirst: Bool) throws {
        try withDirectory { dir in
            let archive = UnlockArchive(directory: dir)
            let sandbox = UnlockRecord(receipt: try receipt(env: "sandbox"), baseline: vector.fingerprints.reversed())
            let damaged = UnlockRecord(receipt: String(vector.receipt.dropLast(2)), baseline: vector.fingerprints)
            for r in goodFirst ? [record, sandbox, damaged] : [sandbox, damaged, record] { try archive.add(r) }
            let records = archive.records()
            #expect(Set(records) == [record, sandbox, damaged])
            #expect(records.filter { verifier([.production]).isValid($0) } == [record])
            #expect(try names(dir).count == 3)
        }
    }

    @Test func addingTheSameRecordTwiceLeavesOneFile() throws {
        try withDirectory { dir in
            let archive = UnlockArchive(directory: dir)
            try archive.add(record)
            try archive.add(record)
            #expect(archive.records() == [record])
            #expect(try names(dir) == [fileName(record)])
        }
    }

    @Test func anEmptyBaselineIsNotArchived() {
        withDirectory { dir in
            let archive = UnlockArchive(directory: dir)
            #expect(throws: UnlockArchiveError.emptyBaseline) {
                try archive.add(UnlockRecord(receipt: vector.receipt, baseline: []))
            }
            #expect(!FileManager.default.fileExists(atPath: dir.path))
            #expect(archive.records().isEmpty)
        }
    }

    @Test func theTokenNeverChoosesThePath() throws {
        try withDirectory { dir in
            let escaping = UnlockRecord(receipt: "../../escape", baseline: vector.fingerprints)
            try UnlockArchive(directory: dir).add(escaping)
            #expect(try names(dir) == [fileName(escaping)])
            #expect(fileName(escaping).hasPrefix(vector.digest + "-"))
            #expect(!FileManager.default.fileExists(atPath: dir.deletingLastPathComponent()
                .appendingPathComponent("escape").path))
        }
    }

    @Test func corruptAndForeignFilesAreSkipped() throws {
        try withDirectory { dir in
            let archive = UnlockArchive(directory: dir)
            try archive.add(record)
            try Data("{not json".utf8).write(to: dir.appendingPathComponent("AAAA.json"))
            try Data(#"{"hello":"world"}"#.utf8).write(to: dir.appendingPathComponent("BBBB.json"))
            try Data([0, 1, 2]).write(to: dir.appendingPathComponent(".DS_Store"))
            // A readable record under any other name is still read.
            let legacy = UnlockRecord(receipt: "v1.legacy.x", baseline: [vector.fingerprints[1]])
            try JSONEncoder().encode(legacy).write(to: dir.appendingPathComponent("legacy.json"))
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder.json"),
                                                    withIntermediateDirectories: false)
            #expect(Set(archive.records()) == [record, legacy])
        }
    }
}
