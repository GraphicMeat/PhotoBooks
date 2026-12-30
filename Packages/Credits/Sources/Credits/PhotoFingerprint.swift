import CryptoKit
import Foundation
import PhotoBookCore

/// The two ways a placed photo is recognised: its `PhotoID`, and its capture
/// date plus pixel size. The second survives a folder that was moved and
/// imported again, because file-based IDs come from the file path.
public struct PhotoFingerprint: Codable, Hashable, Sendable {
    public var id: String
    /// Capture date in whole milliseconds since 1970; nil = unknown.
    public var capturedAt: Int64?
    public var width: Int
    public var height: Int

    public init(id: String, capturedAt: Int64?, width: Int, height: Int) {
        self.id = id
        self.capturedAt = capturedAt
        self.width = width
        self.height = height
    }

    // The synthesized decoder reads both `null` and an absent key as nil.
    // Encoding always writes the key, as `null` when unknown, to keep the
    // shape the server's vector uses.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(capturedAt, forKey: .capturedAt)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
    }
}

extension Book {
    /// One fingerprint per distinct placed photo, in first-seen order: pages
    /// (front cover included), then spreads, then the back cover. Tray photos
    /// and slots whose photo is not in the library do not count. Missing
    /// photos still count, so relinking one never makes it new.
    public var placedFingerprints: [PhotoFingerprint] {
        let library = Dictionary(photoLibrary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let placedIDs = pages.flatMap { $0.photoSlots.map(\.photoID) }
            + spreads.flatMap { $0.photoSlots.map(\.photoID) }
            + (backCover?.photoSlots.map(\.photoID) ?? [])
        var seen = Set<PhotoID>()
        return placedIDs.compactMap { id in
            guard let id, let ref = library[id], seen.insert(id).inserted else { return nil }
            return PhotoFingerprint(
                id: id.rawValue,
                // A damaged book can hold any Double as a date (NaN, infinity,
                // huge); one that does not fit in Int64 counts as unknown.
                capturedAt: ref.captureDate.flatMap { Int64(exactly: ($0.timeIntervalSince1970 * 1000).rounded()) },
                width: ref.pixelWidth,
                height: ref.pixelHeight
            )
        }
    }
}

/// Decides whether a book a customer already paid for may be exported again
/// free. The comparison is always with the baseline set when the book was
/// paid for, never with the last export.
public enum BookUnlockRule {
    private struct DateAndSize: Hashable {
        let capturedAt: Int64
        let width: Int
        let height: Int
    }

    /// Distinct placed photos (by ID) that match no baseline photo by ID, nor
    /// by capture date plus pixel size. Photos without a date match by ID only.
    public static func newPhotoCount(placed: [PhotoFingerprint], baseline: [PhotoFingerprint]) -> Int {
        let baselineIDs = Set(baseline.map(\.id))
        let baselineDates = Set(baseline.compactMap(dateAndSize))
        var seen = Set<String>()
        return placed.filter { photo in
            guard seen.insert(photo.id).inserted, !baselineIDs.contains(photo.id) else { return false }
            guard let key = dateAndSize(photo) else { return true }
            return !baselineDates.contains(key)
        }.count
    }

    /// True while at most half of the distinct placed photos are new. A book
    /// with no placed photos is never the same book.
    public static func isSameBook(placed: [PhotoFingerprint], baseline: [PhotoFingerprint]) -> Bool {
        let placedCount = Set(placed.map(\.id)).count
        guard placedCount > 0 else { return false }
        return newPhotoCount(placed: placed, baseline: baseline) * 2 <= placedCount
    }

    /// The server's baseline digest: one line per photo,
    /// `id TAB capturedAtMillis-or-"-" TAB WIDTHxHEIGHT`, sorted by UTF-8 bytes,
    /// joined with `\n`, SHA-256, base64url without padding. Each credit after
    /// the first one spent on a book has its own digest: a last line
    /// `credit TAB number`, which no photo line can equal.
    public static func digest(of fingerprints: [PhotoFingerprint], credit: Int = 1) -> String {
        var lines = fingerprints
            .map { "\($0.id)\t\($0.capturedAt.map(String.init) ?? "-")\t\($0.width)x\($0.height)" }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        if credit > 1 { lines.append("credit\t\(credit)") }
        let hash = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func dateAndSize(_ photo: PhotoFingerprint) -> DateAndSize? {
        photo.capturedAt.map { DateAndSize(capturedAt: $0, width: photo.width, height: photo.height) }
    }
}
