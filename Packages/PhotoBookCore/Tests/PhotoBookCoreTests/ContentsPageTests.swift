import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct ContentsPageTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-standard-landscape")!

    private func photos(_ chapter: String?, _ count: Int) -> [PhotoRef] {
        (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "\(chapter ?? "-")#\($0)"),
                     source: .file(bookmark: Data()), pixelWidth: 4000, pixelHeight: 3000,
                     captureDate: Date(timeIntervalSinceReferenceDate: Double($0) * 3600),
                     chapter: chapter)
        }
    }

    private func book(_ photos: [PhotoRef]) -> Book {
        engine.makeBook(title: "Fair", photos: photos, preset: preset, style: .standard, seed: 7,
                        contentsTitle: "Contents")
    }

    private func contents(_ book: Book) -> [String] {
        let slot = book.pages.flatMap(\.textSlots).first { $0.isContents == true }
        return slot?.text.string.split(separator: "\n").map(String.init) ?? []
    }

    private func line(_ number: Int, _ title: String, width: Int = 1) -> String {
        String(repeating: "\u{2007}", count: width - "\(number)".count) + "\(number)\u{2003}\(title)"
    }

    private func openerNumber(_ title: String, in book: Book) -> Int {
        book.pages.firstIndex { $0.textSlots.first?.text.string == title }!
    }

    @Test func chapterBookStartsWithItsContents() {
        let book = book(photos("Rides", 6) + photos("Stalls", 6))
        #expect(book.pages[1].textSlots.map(\.text.string).first == "Contents")
        #expect(openerNumber("Rides", in: book) == 2)
        #expect(contents(book) == [line(2, "Rides"), line(openerNumber("Stalls", in: book), "Stalls")])
    }

    @Test func booksWithoutChaptersGetNoContents() {
        #expect(!book(photos(nil, 6)).pages.contains { $0.hasTextLayout })
    }

    @Test func contentsFollowMovedPagesAndNewTitles() {
        var book = book(photos("Rides", 6) + photos("Stalls", 6))
        let opener = openerNumber("Rides", in: book)
        book.pages[opener].textSlots[0].text.string = "Waltzers\nand more"
        for _ in 0..<9 { book.pages.insert(Page(origin: .template(id: "blank")), at: opener + 1) }
        book.refreshContents()
        // Numbers line up, and a title keeps to one line.
        #expect(contents(book) == [line(2, "Waltzers and more", width: 2),
                                   line(openerNumber("Stalls", in: book), "Stalls", width: 2)])
    }

    @Test func fullTextPageWithACaptionIsNoChapter() {
        var book = book(photos("Rides", 6))
        let body = TextSlot(frame: .full, text: StyledText(string: "Story", pointSizeFactor: 0.02),
                            isTopAligned: true)
        let caption = TextSlot(frame: .full, text: StyledText(string: "Note", pointSizeFactor: 0.02))
        book.pages.append(Page(origin: .template(id: "x"), textSlots: [body, caption]))
        book.refreshContents()
        #expect(contents(book).count == 1)
    }

    @Test func addContentsPagePutsOneAfterTheCover() {
        var book = engine.makeBook(title: "Fair", photos: photos("Rides", 6), preset: preset,
                                   style: .standard, seed: 7)
        #expect(!book.hasContents)
        engine.addContentsPage(to: &book, title: "Inhalt", preset: preset)
        #expect(book.hasContents)
        #expect(book.pages[0].role == .cover)
        #expect(contents(book) == [line(2, "Rides")])
    }

    @Test func pageNumbersPrintOnlyInBooksWithContents() throws {
        let plain = book(photos(nil, 6))
        #expect(plain.pageNumberSlot(for: plain.pages[1]) == nil)

        let book = book(photos("Rides", 6))
        #expect(book.pageNumberSlot(for: book.pages[0]) == nil)       // cover
        let slot = try #require(book.pageNumberSlot(for: book.pages[2]))
        #expect(slot.text.string == "2")
        #expect(slot.frame.y >= 1 - book.style.pageMargin - 1e-9)     // inside the bottom margin
    }

    @Test func pageNumberStaysOffPhotosThatReachTheEdge() {
        var book = book(photos("Rides", 6))
        book.pages[3].photoSlots = [PhotoSlot(frame: .full, photoID: book.photoLibrary[0].id)]
        #expect(book.pageNumberSlot(for: book.pages[3]) == nil)
    }

    @Test func shortContentsAreSetLargerThanLongOnes() throws {
        func points(chapters: Int) throws -> Double {
            let book = book((0..<chapters).flatMap { photos("Chapter \($0)", 1) })
            let slot = try #require(book.pages[1].textSlots.last)
            // The list always fits its box, at about 1.3 lines per line of type.
            #expect(Double(chapters) * slot.text.pointSizeFactor * 1.3 <= slot.frame.height)
            return slot.text.pointSizeFactor * preset.trimSize.height * 72
        }
        #expect(abs(try points(chapters: 3) - 18) < 1e-9)
        #expect(try points(chapters: 24) < 14)
    }
}
