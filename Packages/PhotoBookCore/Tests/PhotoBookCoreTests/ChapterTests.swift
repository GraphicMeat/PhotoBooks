import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct ChapterTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-standard-landscape")!

    /// `count` photos of one folder, an hour apart from `start`.
    private func photos(_ chapter: String?, _ count: Int, start: Int = 0) -> [PhotoRef] {
        (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "\(chapter ?? "-")#\(start + $0)"),
                     source: .file(bookmark: Data()), pixelWidth: 4000, pixelHeight: 3000,
                     captureDate: Date(timeIntervalSinceReferenceDate: Double(start + $0) * 3600),
                     chapter: chapter)
        }
    }

    private func book(_ photos: [PhotoRef]) -> Book {
        engine.makeBook(title: "Fair", photos: photos, preset: preset, style: .standard, seed: 7)
    }

    /// Interior pages as text: "[Title]" for an opener, else the folders on the page.
    private func outline(_ book: Book) -> [String] {
        let library = Dictionary(uniqueKeysWithValues: book.photoLibrary.map { ($0.id, $0) })
        var result: [String] = []
        for page in book.pages where page.role == .standard {
            let entry = page.hasTextLayout
                ? "[\(page.textSlots[0].text.string)]"
                : Set(page.photoSlots.compactMap { $0.photoID.flatMap { library[$0]?.chapter } ?? "-" })
                    .sorted().joined(separator: "+")
            if result.last != entry { result.append(entry) }
        }
        return result
    }

    @Test func eachFolderOpensItsOwnChapterAndDatesSortInside() {
        // Dates interleave: without chapters the two folders would mix.
        let book = book(photos("Stalls", 7, start: 1) + photos("Rides", 7))
        #expect(outline(book) == ["[Rides]", "Rides", "[Stalls]", "Stalls"])
        let rides = book.pages.flatMap(\.photoSlots).compactMap(\.photoID?.rawValue)
            .dropFirst().filter { $0.hasPrefix("Rides") }     // drop the cover's copy
        #expect(Set(rides).count == 7)
    }

    @Test func foldersSortByNumberAndSubfoldersStayInsideTheirChapter() {
        let book = book(photos("10 Stalls", 4) + photos("2 Rides/Waltzers", 4)
                        + photos("2 Rides 2", 4) + photos("2 Rides/Carousels", 4) + photos(nil, 4))
        // Photos lying next to the folders come first, without an opener. A
        // subfolder starts a new page, not a new chapter.
        #expect(outline(book) == ["-", "[2 Rides]", "2 Rides/Carousels", "2 Rides/Waltzers",
                                  "[2 Rides 2]", "2 Rides 2", "[10 Stalls]", "10 Stalls"])
    }

    @Test func openerIsProtectedAndHasRoomForAnIntro() throws {
        let opener = try #require(book(photos("Rides", 4)).pages.first { $0.hasTextLayout })
        #expect(opener.textSlots.count == 2)
        #expect(opener.textSlots.allSatisfy { $0.isLocked })
        #expect(opener.textSlots[1].isTopAligned == true && opener.textSlots[1].text.string.isEmpty)
        #expect(opener.photoSlots.isEmpty)
    }

    @Test func newestFirstReversesInsideChaptersOnly() {
        // An added photo without a folder must not push photos over an opener.
        var book = book(photos("Rides", 9) + photos("Stalls", 9))
        book.photoLibrary += photos(nil, 1, start: 500)
        book = engine.placeRemaining(book, preset: preset, seed: 3)
        let before = outline(book)
        let flipped = engine.resequence(book, order: .newestFirst, preset: preset, seed: 5)

        #expect(outline(flipped).filter { $0.hasPrefix("[") } == ["[Rides]", "[Stalls]"])
        #expect(outline(flipped).prefix(3) == before.prefix(3))
        let first = flipped.pages.first { $0.role == .standard && !$0.hasTextLayout }
        #expect(first?.photoSlots.contains { $0.photoID?.rawValue == "Rides#8" } == true)
    }

    @Test func rebuildingPagesKeepsChaptersApart() {
        let book = book(photos("A/x", 5) + photos("A/y", 5) + photos("B", 5))
        #expect(outline(engine.repaginateBook(book, preset: preset, seed: 9)) == outline(book))
    }

    @Test func photosWithoutFoldersGetNoOpeners() {
        #expect(!book(photos(nil, 12)).pages.contains { $0.hasTextLayout })
    }
}
