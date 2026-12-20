import Foundation
import Testing
import PhotoBookCore
@testable import Credits

@Suite struct BookUnlockRuleTests {
    // Shared with the server's tests and uses a test key. The digest must
    // match the server byte for byte.
    private struct Vector: Decodable { let fingerprints: [PhotoFingerprint]; let digest: String }
    private static let vector: Vector = {
        let url = Bundle.module.url(forResource: "photobooks-unlock-vector", withExtension: "json",
                                    subdirectory: "Fixtures")!
        return try! JSONDecoder().decode(Vector.self, from: Data(contentsOf: url))
    }()
    private var vector: Vector { Self.vector }

    /// Photos with a distinct ID, date and size per index, so photos from
    /// different ranges never match each other by date and size.
    private func photos(_ range: Range<Int>) -> [PhotoFingerprint] {
        range.map { PhotoFingerprint(id: "p\($0)", capturedAt: 1_700_000_000_000 + Int64($0) * 1000,
                                     width: 4000 + $0, height: 3000) }
    }

    // MARK: - The rule

    @Test(arguments: [(new: 5, placed: 10, same: true), (6, 10, false), (0, 1, true), (1, 1, false)])
    func limitIsHalf(_ c: (new: Int, placed: Int, same: Bool)) {
        let baseline = photos(0..<10)
        let placed = photos(0..<(c.placed - c.new)) + photos(100..<(100 + c.new))
        #expect(BookUnlockRule.isSameBook(placed: placed, baseline: baseline) == c.same)
    }

    @Test func newPhotosAreCounted() {
        #expect(BookUnlockRule.newPhotoCount(placed: photos(0..<4) + photos(100..<103), baseline: photos(0..<10)) == 3)
        #expect(BookUnlockRule.newPhotoCount(placed: photos(0..<4), baseline: photos(0..<10)) == 0)
    }

    @Test func nothingPlacedIsNeverTheSameBook() {
        #expect(!BookUnlockRule.isSameBook(placed: [], baseline: photos(0..<10)))
        #expect(!BookUnlockRule.isSameBook(placed: [], baseline: []))
    }

    @Test func removingPhotosKeepsTheSameBook() {
        #expect(BookUnlockRule.isSameBook(placed: photos(9..<10), baseline: photos(0..<10)))
    }

    @Test func aNewIDWithEqualDateAndSizeMatches() {
        let baseline = photos(0..<10)
        let reimported = baseline.map {
            PhotoFingerprint(id: "moved/\($0.id)", capturedAt: $0.capturedAt, width: $0.width, height: $0.height)
        }
        #expect(BookUnlockRule.newPhotoCount(placed: reimported, baseline: baseline) == 0)
        #expect(BookUnlockRule.isSameBook(placed: reimported, baseline: baseline))
    }

    @Test func aNewIDWithAnotherDateOrSizeIsNew() {
        let base = PhotoFingerprint(id: "a", capturedAt: 1000, width: 40, height: 30)
        let otherDate = PhotoFingerprint(id: "b", capturedAt: 1001, width: 40, height: 30)
        let otherSize = PhotoFingerprint(id: "c", capturedAt: 1000, width: 30, height: 40)
        #expect(BookUnlockRule.newPhotoCount(placed: [otherDate, otherSize], baseline: [base]) == 2)
    }

    @Test func withoutADateOnlyTheIDMatches() {
        let undated = PhotoFingerprint(id: "a", capturedAt: nil, width: 40, height: 30)
        let undatedTwin = PhotoFingerprint(id: "b", capturedAt: nil, width: 40, height: 30)
        let dated = PhotoFingerprint(id: "c", capturedAt: 1000, width: 40, height: 30)
        // Undated photos of equal size never match each other.
        #expect(BookUnlockRule.newPhotoCount(placed: [undatedTwin], baseline: [undated]) == 1)
        // An undated placed photo does not match a dated baseline photo, nor the reverse.
        #expect(BookUnlockRule.newPhotoCount(placed: [undatedTwin], baseline: [dated]) == 1)
        #expect(BookUnlockRule.newPhotoCount(placed: [dated], baseline: [undated]) == 1)
        // The same ID still matches, even if the date was learned later.
        let sameIDDated = PhotoFingerprint(id: "a", capturedAt: 5000, width: 40, height: 30)
        #expect(BookUnlockRule.newPhotoCount(placed: [undated, sameIDDated], baseline: [undated]) == 0)
    }

    /// A newer app can read another capture date from the same file (the
    /// date chain changed when TIFF `DateTime` was ranked below the capture
    /// fields), and relinking re-reads it. A photo that kept its ID still
    /// matches, so the book stays the same book.
    @Test func theSameIDMatchesWhateverItsDateNowReads() {
        let baseline = photos(0..<10)
        let reread = baseline.map {
            PhotoFingerprint(id: $0.id, capturedAt: $0.capturedAt.map { $0 - 86_400_000 }, width: $0.width, height: $0.height)
        }
        #expect(BookUnlockRule.newPhotoCount(placed: reread, baseline: baseline) == 0)
        #expect(BookUnlockRule.isSameBook(placed: reread, baseline: baseline))
    }

    @Test func duplicatePlacedEntriesCountOnce() {
        let new = photos(100..<101)
        let placed = photos(0..<1) + new + new
        // Counted by ID: 1 new of 2 distinct photos is still the same book.
        #expect(BookUnlockRule.newPhotoCount(placed: placed, baseline: photos(0..<10)) == 1)
        #expect(BookUnlockRule.isSameBook(placed: placed, baseline: photos(0..<10)))
    }

    @Test func duplicatesDoNotInflateThePlacedCount() {
        let old = photos(0..<1)
        // 3 distinct photos, 2 new: not the same book. A raw count of 5 would say it is.
        let placed = old + old + old + photos(100..<102)
        #expect(BookUnlockRule.newPhotoCount(placed: placed, baseline: photos(0..<10)) == 2)
        #expect(!BookUnlockRule.isSameBook(placed: placed, baseline: photos(0..<10)))
    }

    @Test(arguments: [(new: 2, same: true), (3, false)])
    func oddCountsRoundDown(_ c: (new: Int, same: Bool)) {
        let placed = photos(0..<(5 - c.new)) + photos(100..<(100 + c.new))
        #expect(BookUnlockRule.isSameBook(placed: placed, baseline: photos(0..<10)) == c.same)
    }

    // MARK: - Digest

    @Test func digestMatchesTheServer() { #expect(BookUnlockRule.digest(of: vector.fingerprints.shuffled()) == vector.digest) }

    @Test func digestSortsByUTF8BytesWithoutNormalizing() {
        // Decomposed "é" (e + U+0301) sorts before "f" by UTF-8 bytes, but after
        // it by Swift String ordering. Expected value from openssl over
        // "e\u{301}\t-\t1x1\nf\t-\t1x1".
        let decomposed = PhotoFingerprint(id: "e\u{301}", capturedAt: nil, width: 1, height: 1)
        let f = PhotoFingerprint(id: "f", capturedAt: nil, width: 1, height: 1)
        #expect(BookUnlockRule.digest(of: [f, decomposed]) == "xEyrN9NJTKvxW__ywFgwskRXYJ5gYEXa-rUmT174pFE")
        let composed = PhotoFingerprint(id: "\u{e9}", capturedAt: nil, width: 1, height: 1)
        #expect(BookUnlockRule.digest(of: [f, composed]) != BookUnlockRule.digest(of: [f, decomposed]))
    }

    // MARK: - Codable

    @Test func fingerprintCodableMatchesTheFixture() throws {
        let undated = try #require(vector.fingerprints.first { $0.capturedAt == nil })
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(undated)) as! [String: Any]
        #expect(Set(json.keys) == ["id", "capturedAt", "width", "height"])
        #expect(json["capturedAt"] is NSNull)
        #expect(vector.fingerprints.map(\.capturedAt) == [1_797_400_000_123, 1_700_000_000_000, nil])
    }

    @Test func aMissingDateDecodesFromAnAbsentKey() throws {
        let data = Data(#"{"id":"a","width":2,"height":3}"#.utf8)
        let decoded = try JSONDecoder().decode(PhotoFingerprint.self, from: data)
        #expect(decoded == PhotoFingerprint(id: "a", capturedAt: nil, width: 2, height: 3))
    }

    // MARK: - Fingerprints from a book

    private func ref(_ id: String, _ date: Date?, _ w: Int = 4000, _ h: Int = 3000) -> PhotoRef {
        PhotoRef(id: PhotoID(rawValue: id), source: .photoKit(localIdentifier: id),
                 pixelWidth: w, pixelHeight: h, captureDate: date)
    }

    private func page(_ ids: [String], role: PageRole = .standard) -> Page {
        Page(role: role, origin: .template(id: "t"),
             photoSlots: ids.map { PhotoSlot(frame: .full, photoID: PhotoID(rawValue: $0)) })
    }

    private func book() -> Book {
        var book = Book(title: "T", presetID: "p", style: .standard)
        book.photoLibrary = [
            ref("cover", Date(timeIntervalSince1970: 1)),
            ref("a", Date(timeIntervalSince1970: 2)),
            ref("tray", Date(timeIntervalSince1970: 3)),
            ref("undated", nil, 1080, 1920),
        ]
        return book
    }

    @Test func aFrontCoverPhotoCounts() {
        var b = book()
        b.pages = [page(["cover"], role: .cover)]
        #expect(b.placedFingerprints == [PhotoFingerprint(id: "cover", capturedAt: 1000, width: 4000, height: 3000)])
    }

    @Test func trayPhotosDoNotCount() {
        var b = book()
        b.pages = [page(["a"])]
        #expect(b.placedFingerprints.map(\.id) == ["a"])
    }

    @Test func aPhotoOnAPageASpreadAndTheBackCoverCountsOnce() {
        var b = book()
        let spread = Spread(origin: .template(id: "s"),
                            photoSlots: [SpreadPhotoSlot(frame: .full, photoID: PhotoID(rawValue: "a"))])
        b.spreads = [spread]
        // The spread's photo also appears as sliced slots on both of its pages.
        b.pages = [page(["a"]), page(["a"]), page(["a", "undated"])]
        b.backCover = page(["a"], role: .backCover)
        #expect(b.placedFingerprints == [
            PhotoFingerprint(id: "a", capturedAt: 2000, width: 4000, height: 3000),
            PhotoFingerprint(id: "undated", capturedAt: nil, width: 1080, height: 1920),
        ])
    }

    @Test func spreadAndBackCoverPhotosCount() {
        var b = book()
        b.spreads = [Spread(origin: .template(id: "s"),
                            photoSlots: [SpreadPhotoSlot(frame: .full, photoID: PhotoID(rawValue: "a"))])]
        b.backCover = page(["cover"], role: .backCover)
        #expect(Set(b.placedFingerprints.map(\.id)) == ["a", "cover"])
    }

    @Test func photosMissingFromTheLibraryAndEmptySlotsDoNotCount() {
        var b = book()
        var p = page(["gone", "a"])
        p.photoSlots.append(PhotoSlot(frame: .full))
        b.pages = [p]
        #expect(b.placedFingerprints.map(\.id) == ["a"])
    }

    @Test(arguments: [1e300, Double.infinity, -Double.infinity, Double.nan])
    func aDateThatDoesNotFitIsUnknown(_ seconds: Double) {
        var b = book()
        b.photoLibrary = [ref("x", Date(timeIntervalSince1970: seconds))]
        b.pages = [page(["x"])]
        #expect(b.placedFingerprints == [PhotoFingerprint(id: "x", capturedAt: nil, width: 4000, height: 3000)])
    }

    @Test func capturedAtIsRoundedToWholeMillisecondsAndSurvivesEncoding() throws {
        var b = book()
        b.photoLibrary = [ref("x", Date(timeIntervalSince1970: 1_797_400_000.1236))]
        b.pages = [page(["x"])]
        #expect(b.placedFingerprints.first?.capturedAt == 1_797_400_000_124)
        let reopened = try BookSerializer.decode(BookSerializer.encode(b))
        #expect(reopened.placedFingerprints == b.placedFingerprints)
    }
}
