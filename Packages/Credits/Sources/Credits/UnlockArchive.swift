import CryptoKit
import Foundation

/// A server receipt together with the baseline it was issued for. The
/// baseline stays on the device; the server only ever saw its digest.
public struct UnlockRecord: Codable, Hashable, Sendable {
    public var receipt: String
    public var baseline: [PhotoFingerprint]

    public init(receipt: String, baseline: [PhotoFingerprint]) {
        self.receipt = receipt
        self.baseline = baseline
    }
}

/// The contents of `unlock.json`. A file with a newer version still decodes
/// its records, so an older app never drops them.
public struct UnlockFile: Codable, Equatable, Sendable {
    public var version: Int
    public var records: [UnlockRecord]

    public init(version: Int = 1, records: [UnlockRecord] = []) {
        self.version = version
        self.records = records
    }
}

public enum UnlockArchiveError: Error, Equatable {
    /// A record with no baseline photos can never be valid.
    case emptyBaseline
}

/// The Application Support copy of every receipt: one JSON file per receipt,
/// named `<baseline digest>-<SHA-256 of the receipt, lowercase hex>.json`.
/// Different receipts for one book each keep their own file, so a sandbox or
/// damaged receipt never replaces a good one. It keeps a receipt when a book
/// was closed unsaved or saved by an older app that dropped `unlock.json`.
/// Records are not verified here; use `ReceiptVerifier`.
public final class UnlockArchive: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Every readable record in any `.json` file, whatever its name, ordered
    /// by file name. Corrupt and foreign files are skipped; a missing
    /// directory has no records.
    public func records() -> [UnlockRecord] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == "json" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(UnlockRecord.self, from: data)
            }
    }

    /// Writes the record atomically. Adding the same record again rewrites the
    /// same file; another receipt for the same baseline gets a file of its
    /// own. The name is built from two hashes computed here, so no input can
    /// choose the path. Throws `emptyBaseline` and writes nothing for a record
    /// with no baseline photos.
    public func add(_ record: UnlockRecord) throws {
        guard !record.baseline.isEmpty else { throw UnlockArchiveError.emptyBaseline }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: directory.appendingPathComponent(Self.fileName(for: record)),
                                         options: .atomic)
    }

    /// `<baseline digest>-<SHA-256 of the receipt text, lowercase hex>.json`.
    static func fileName(for record: UnlockRecord) -> String {
        let receiptHash = SHA256.hash(data: Data(record.receipt.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(BookUnlockRule.digest(of: record.baseline))-\(receiptHash).json"
    }
}
