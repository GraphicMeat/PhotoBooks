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

    private func listPoints(_ book: Book) throws -> Double {
        let slot = try #require(book.pages[1].textSlots.last)
        return slot.text.pointSizeFactor * preset.trimSize.height * 72
    }

    /// Lines the list takes at about 0.5 em a character, against its box.
    private func listFits(_ book: Book) throws -> Bool {
        let slot = try #require(book.pages[1].textSlots.last), points = try listPoints(book)
        let perLine = slot.frame.width * preset.trimSize.width * 72 / (points * 0.5)
        let lines = contents(book).reduce(0.0) { $0 + (Double($1.count) / perLine).rounded(.up) }
        return lines * points * 1.5 <= slot.frame.height * preset.trimSize.height * 72
    }

    @Test func shortContentsAreSetAt18Points() throws {
        #expect(abs(try listPoints(book(["Rides", "Stalls", "Signs"].flatMap { photos($0, 1) })) - 18) < 1e-9)
    }

    @Test(arguments: [8, 12, 14, 16, 18, 20, 24], [10, 40, 60, 100])
    func contentsFitTheirBox(chapters: Int, letters: Int) throws {
        let book = book((0..<chapters).flatMap {
            photos("\($0) " + String(repeating: "fair ", count: letters / 5), 1)
        })
        #expect(contents(book).count == chapters)
        #expect(try listFits(book))
        // Shrinks no further than it must.
        #expect(try listPoints(book) >= (letters <= 40 ? 9 : 6))
    }

    @Test func contentsShrinkWhenChaptersAreAddedButKeepAChosenSize() throws {
        var book = book(["Rides", "Stalls", "Signs"].flatMap { photos($0, 1) })
        let small = 9 / (preset.trimSize.height * 72)
        var chosen = book
        chosen.pages[1].textSlots[1].text.pointSizeFactor = small
        chosen.refreshContents()
        #expect(chosen.pages[1].textSlots[1].text.pointSizeFactor == small)

        let opener = book.pages[openerNumber("Rides", in: book)]
        for number in 0..<21 {
            var page = Page(origin: opener.origin, textSlots: opener.textSlots)
            page.textSlots[0].text.string = "Another chapter of the fair \(number)"
            book.pages.append(page)
        }
        book.refreshContents()
        #expect(contents(book).count == 24)
        #expect(try listFits(book))
    }

    @Test func shortContentsStartLowerOnThePage() throws {
        func top(_ chapters: Int) -> Double { book((0..<chapters).flatMap { photos("C\($0)", 1) }).pages[1].textSlots[0].frame.y }
        #expect(top(6) > 0.25)
        #expect(abs(top(20) - 0.1) < 1e-9)
    }

    /// "2" on the page that opens the chapter, then "3 Rides".
    @Test func theChapterStandsNextToThePageNumber() throws {
        var book = book(photos("Rides", 30))
        for index in book.pages.indices { book.pages[index].photoSlots = [] }
        #expect(try #require(book.pageNumberSlot(for: book.pages[2])).text.string == "2")
        #expect(try #require(book.pageNumberSlot(for: book.pages[3])).text.string == "3\u{2003}Rides")
        // Too long a name is left out, not cut.
        let title = book.pages[2].textSlots.firstIndex { $0.isTitle == true }!
        book.pages[2].textSlots[title].text.string = String(repeating: "Dodgems ", count: 40)
        #expect(try #require(book.pageNumberSlot(for: book.pages[3])).text.string == "3")
    }

    private func bare(_ footer: FooterStyle) -> Book {
        var book = Book(title: "WALTZER", presetID: preset.id, style: .standard)
        book.style.footer = footer
        book.pages = [Page(role: .cover, origin: .template(id: "c"))] + (0..<4).map { _ in Page(origin: .template(id: "p")) }
        book.pages[2].sectionName = "FACES"
        return book
    }

    private func footers(_ book: Book) -> [String?] { book.pages.map { book.pageNumberSlot(for: $0)?.text.string } }

    /// The number is on the outside, the name inside.
    @Test func footerShowsNumberAndNameOnTheSidesTheUserPicks() {
        #expect(footers(bare(FooterStyle())) == [nil, "1\tWALTZER", "FACES\t2", "3\tWALTZER", "FACES\t4"])
        #expect(footers(bare(FooterStyle(pages: .odd, leftName: .none, firstNumber: 2))) == [nil, nil, "FACES\t3", nil, "FACES\t5"])
        #expect(footers(bare(FooterStyle(pages: .even, leftName: .none, firstNumber: 2))) == [nil, "2\t", nil, "4\t", nil])
        #expect(footers(bare(FooterStyle(pages: .none))) == [nil, nil, nil, nil, nil])
        #expect(bare(FooterStyle()).pageNumberSlot(for: bare(FooterStyle()).pages[1])?.text.isRuled != false)
    }

    @Test func footerMakesRoomForPhotosAndKeepsTheNumber() throws {
        var book = bare(FooterStyle())
        book.pages[1].photoSlots = [PhotoSlot(frame: NormRect(x: 0.5, y: 0, width: 0.5, height: 1))]
        let slot = try #require(book.pageNumberSlot(for: book.pages[1]))
        #expect(slot.text.string == "1\t" && slot.frame.maxX < 0.5)
        book.pages[1].photoSlots[0].frame = .full
        #expect(book.pageNumberSlot(for: book.pages[1]) == nil)
    }

    /// The empty page before a two-page photo counts, so left pages stay odd.
    @Test func numbersCountTheEmptyPageBeforeASpread() {
        var book = bare(FooterStyle(leftName: .none, rightName: .none))
        (book.pages[2].half, book.pages[3].half) = (.left, .right)
        #expect(footers(book) == [nil, "1\t", "3\t", "\t4", "5\t"])
    }

    @Test func footerAndStylesAreSavedWithTheBook() throws {
        var book = bare(FooterStyle(pages: .odd, isDotted: false, firstNumber: 9))
        book.style.textStyles = ["body": TextStyle(fontName: "Futura-Medium", pointSizeFactor: 0.02, alignment: .justified,
                                                   tracking: 0.1, isRuled: true, hasLeadIn: true)]
        #expect(try BookSerializer.decode(BookSerializer.encode(book)) == book)
    }
}
