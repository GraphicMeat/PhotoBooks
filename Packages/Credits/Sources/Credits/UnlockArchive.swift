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

/// The Application Support copy of every receipt: one JSON file per baseline
/// digest. It keeps a receipt when a book was closed unsaved or saved by an
/// older app that dropped `unlock.json`. Records are not verified here; use
/// `ReceiptVerifier`.
public final class UnlockArchive: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Every readable record, ordered by file name. Corrupt and foreign files
    /// are skipped; a missing directory has no records.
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

    /// Writes the record atomically, replacing any record with the same
    /// baseline digest. The file name comes from the digest computed here,
    /// never from the receipt, so no input can choose the path.
    public func add(_ record: UnlockRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let url = directory.appendingPathComponent(BookUnlockRule.digest(of: record.baseline) + ".json")
        try encoder.encode(record).write(to: url, options: .atomic)
    }
}
