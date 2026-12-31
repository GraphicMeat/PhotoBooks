import Foundation
import PhotoBookCore
import Testing
@testable import EditCore

@Suite struct PageInsertionTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-small-square")!
    private typealias Fixture = EditMutationsTests
    private let id = UUID()

    /// The fixture with its two interior pages as one two-page photo.
    private func spreadBook() -> Book {
        var book = Fixture.fixtureBook()
        let spreadID = UUID()
        for (index, half) in [(1, SpreadHalf.left), (2, .right)] {
            book.pages[index].spreadID = spreadID
            book.pages[index].half = half
        }
        return book
    }

    private func insertBlank(_ book: inout Book, beside pageID: UUID, before: Bool) -> [UUID] {
        EditMutations.insertPages([Page(id: id, origin: .template(id: "blank"))], in: &book, beside: pageID, before: before)
        return book.pages.map(\.id)
    }

    // MARK: Before and after

    @Test func insertsBeforeAndAfterAPage() {
        var book = Fixture.fixtureBook()
        #expect(insertBlank(&book, beside: Fixture.page2ID, before: true)
            == [Fixture.coverPageID, Fixture.page1ID, id, Fixture.page2ID])
        book = Fixture.fixtureBook()
        #expect(insertBlank(&book, beside: Fixture.page2ID, before: false)
            == [Fixture.coverPageID, Fixture.page1ID, Fixture.page2ID, id])
    }

    @Test func theCoverStaysFirst() {
        var book = Fixture.fixtureBook()
        #expect(insertBlank(&book, beside: Fixture.coverPageID, before: false)[1] == id)
        book = Fixture.fixtureBook()
        #expect(!insertBlank(&book, beside: Fixture.coverPageID, before: true).contains(id))
    }

    @Test(arguments: [Fixture.page1ID, Fixture.page2ID])
    func aTwoPagePhotoIsNeverSplit(half: UUID) {
        var book = spreadBook()
        #expect(insertBlank(&book, beside: half, before: true)
            == [Fixture.coverPageID, id, Fixture.page1ID, Fixture.page2ID])
        book = spreadBook()
        #expect(insertBlank(&book, beside: half, before: false)
            == [Fixture.coverPageID, Fixture.page1ID, Fixture.page2ID, id])
    }

    // MARK: Empty pages

    @Test func aPhotoPlaceTakesTheShapeOfItsFirstPhoto() {
        for withText in [false, true] {
            var book = Fixture.fixtureBook()
            _ = insertBlank(&book, beside: Fixture.page1ID, before: false)
            #expect(book.pages[2].isBlank)
            let slotID = UUID()
            EditMutations.addPhotoPlace(in: &book, pageID: id, slotID: slotID, withText: withText, engine: engine, preset: preset)
            #expect(book.pages[2].photoSlots.map(\.id) == [slotID] && book.pages[2].photoSlots[0].photoID == nil)
            #expect(book.pages[2].photoSlots[0].isLocked)       // a rebuild must not swallow the page
            #expect(book.pages[2].textSlots.count == (withText ? 1 : 0))
            #expect(!book.pages[2].isBlank)

            // p5 is square, p1 is 3:2: both come out whole.
            EditMutations.assignPhoto(in: &book, photoID: PhotoID(rawValue: "p1"), toSlot: slotID, pageSize: preset.trimSize)
            EditMutations.layOutPhotoPlace(in: &book, slotID: slotID, engine: engine, preset: preset)
            let page = book.pages[2], slot = page.photoSlots[0]
            #expect(page.photoSlots.count == 1 && slot.photoID == PhotoID(rawValue: "p1") && slot.isLocked)
            #expect(page.textSlots.count == (withText ? 1 : 0))
            if withText { #expect(abs(slot.frame.aspectRatio - 1.5) < 0.01) }

            // Only the first photo moves the place.
            let laidOut = book
            EditMutations.layOutPhotoPlace(in: &book, slotID: slot.id, engine: engine, preset: preset)
            #expect(book == laidOut)
        }
    }

    private func addPlace(_ book: inout Book, _ pageID: UUID, withText: Bool = false) -> UUID {
        let slotID = UUID()
        EditMutations.addPhotoPlace(in: &book, pageID: pageID, slotID: slotID, withText: withText, engine: engine, preset: preset)
        return slotID
    }

    private func overlap(_ frames: [NormRect]) -> Bool {
        frames.indices.contains { i in frames[..<i].contains {
            min($0.maxX, frames[i].maxX) - max($0.x, frames[i].x) > 1e-6 && min($0.maxY, frames[i].maxY) - max($0.y, frames[i].y) > 1e-6
        } }
    }

    @Test func aPageWithPhotosMakesRoomForMore() {
        var book = Fixture.fixtureBook()
        let first = addPlace(&book, Fixture.page1ID), second = addPlace(&book, Fixture.page1ID)
        #expect(book.pages[1].photoSlots.map(\.photoID?.rawValue) == ["p2", "p3", nil, nil])
        #expect(book.pages[1].photoSlots.suffix(2).map(\.id) == [first, second])
        #expect(!overlap(book.pages[1].photoSlots.map(\.frame)))
        #expect(book.photoLibrary == Fixture.fixtureBook().photoLibrary)

        // Filling one keeps the other.
        EditMutations.assignPhoto(in: &book, photoID: PhotoID(rawValue: "p5"), toSlot: first, pageSize: preset.trimSize)
        EditMutations.layOutPhotoPlace(in: &book, slotID: first, engine: engine, preset: preset)
        #expect(book.pages[1].photoSlots.map(\.photoID?.rawValue) == ["p2", "p3", "p5", nil])
        #expect(book.pages[1].photoSlots.last?.id == second)
        #expect(!overlap(book.pages[1].photoSlots.map(\.frame)))
    }

    @Test func photoAndTextOnAPageWithPhotos() {
        var book = Fixture.fixtureBook()
        _ = addPlace(&book, Fixture.page1ID, withText: true)
        #expect(book.pages[1].photoSlots.count == 3 && book.pages[1].textSlots.count == 1)
        #expect(!overlap(book.pages[1].photoSlots.map(\.frame) + book.pages[1].textSlots.map(\.frame)))
        // A second time the page has a text already, which stays.
        _ = addPlace(&book, Fixture.page1ID, withText: true)
        #expect(book.pages[1].photoSlots.count == 4 && book.pages[1].textSlots.count == 2)
    }

    /// Text on a page with photos never lands on a photo, however often it is asked for.
    @Test func photosMakeRoomForText() {
        for start in [[], ["Our story"]] {
            var book = Fixture.fixtureBook()
            for text in start {
                EditMutations.addTextSlot(in: &book, pageID: Fixture.page1ID)
                book.pages[1].textSlots[0].text.string = text
            }
            for count in 1...3 {
                let textID = UUID()
                EditMutations.addTextPlace(in: &book, pageID: Fixture.page1ID, id: textID, engine: engine, preset: preset)
                let page = book.pages[1]
                #expect(page.textSlots.count == start.count + count && page.photoSlots.count == 2)
                #expect(page.textSlots.contains { $0.id == textID && $0.text.string.isEmpty })
                // The written text stays first; the new box is no title above it.
                #expect(count > 1 || page.textSlots.last?.id == textID)
                #expect(page.textSlots.allSatisfy { $0.styleRole != .title })
                #expect(page.textSlots.map(\.text.string).filter { !$0.isEmpty } == start)
                #expect(!overlap(page.photoSlots.map(\.frame) + page.textSlots.map(\.frame)))
            }
            _ = addPlace(&book, Fixture.page1ID, withText: true)
            for _ in 0..<3 {
                #expect(book.pages[1].photoSlots.count == 3 && book.pages[1].textSlots.count == start.count + 4)
                #expect(!overlap(book.pages[1].photoSlots.map(\.frame) + book.pages[1].textSlots.map(\.frame)))
                shuffle(&book)
            }
        }
    }

    /// Nothing to move on these: the box goes on top, as from the toolbar.
    @Test func textOnPagesThatKeepTheirLayout() {
        var book = spreadBook()
        _ = insertBlank(&book, beside: Fixture.page2ID, before: false)
        for pageID in [Fixture.page1ID, id] {
            var expected = book
            let textID = UUID()
            EditMutations.addTextSlot(in: &expected, pageID: pageID, id: textID)
            EditMutations.addTextPlace(in: &book, pageID: pageID, id: textID, engine: engine, preset: preset)
            #expect(book == expected)
        }
    }

    @Test func shuffleOffersNoTinyPhotos() {
        for n in 2...6 {
            var book = Fixture.fixtureBook()
            let photos = (0..<n).map { PhotoRef(id: PhotoID(rawValue: "w\($0)"), source: .file(bookmark: Data()), pixelWidth: $0 % 2 == 0 ? 3000 : 2000, pixelHeight: $0 % 2 == 0 ? 2000 : 3000) }
            book.photoLibrary += photos
            book.pages[1].photoSlots = photos.map { PhotoSlot(frame: .full, photoID: $0.id) }
            var areas: [Double] = []
            for _ in 0..<8 {
                shuffle(&book)
                areas.append(book.pages[1].photoSlots.reduce(0) { $0 + $1.frame.width * $1.frame.height })
            }
            #expect(areas.min()! >= areas.max()! * 0.4, "\(n) photos")
            #expect(Set(areas).count > 2, "\(n) photos")
        }
    }

    @Test func aPhotoGoesBesideATextNotUnderIt() {
        var book = Fixture.fixtureBook()
        _ = insertBlank(&book, beside: Fixture.page1ID, before: false)
        EditMutations.addTextSlot(in: &book, pageID: id)
        _ = addPlace(&book, id)
        #expect(book.pages[2].textSlots.map(\.text.string) == ["Text"])
        #expect(!overlap(book.pages[2].photoSlots.map(\.frame) + book.pages[2].textSlots.map(\.frame)))
    }

    @Test func aFullPageStillGetsAPlace() {
        var book = Fixture.fixtureBook()
        for count in 3...14 {
            _ = addPlace(&book, Fixture.page1ID)
            #expect(book.pages[1].photoSlots.count == count)
        }
    }

    @Test func noPlaceOnLockedPagesCoversAndSpreads() {
        var book = spreadBook()
        book.pages.append(Page(id: id, origin: .template(id: "blank"), isLocked: true))
        let copy = book
        for page in [Fixture.coverPageID, Fixture.page1ID, id] { _ = addPlace(&book, page, withText: true) }
        #expect(book == copy)
    }

    // MARK: Shuffle

    private func shuffle(_ book: inout Book) {
        EditMutations.shuffleLayout(in: &book, pageID: Fixture.page1ID, engine: engine, preset: preset)
    }

    @Test func shuffleGoesThroughLayoutsAndKeepsContent() {
        var book = Fixture.fixtureBook()
        book.pages[1].photoSlots[0].isLocked = true       // as after a replaced photo
        EditMutations.addTextSlot(in: &book, pageID: Fixture.page1ID)
        let place = addPlace(&book, Fixture.page1ID), texts = book.pages[1].textSlots
        var seen: [[NormRect]] = []
        for _ in 0..<4 {
            let before = book.pages[1].photoSlots.map(\.frame)
            shuffle(&book)
            #expect(book.pages[1].photoSlots.map(\.photoID?.rawValue) == ["p2", "p3", nil])
            #expect(book.pages[1].photoSlots.last?.id == place && book.pages[1].textSlots == texts)
            #expect(book.pages[1].photoSlots.map(\.frame) != before)
            if !seen.contains(book.pages[1].photoSlots.map(\.frame)) { seen.append(book.pages[1].photoSlots.map(\.frame)) }
        }
        #expect(seen.count > 2)
    }

    @Test func shuffleKeepsTheTextOfATextLayout() {
        var book = Fixture.fixtureBook()
        _ = addPlace(&book, Fixture.page1ID, withText: true)
        var text = book.pages[1].textSlots[0].text
        text.string = "Our story"
        EditMutations.setText(in: &book, slotID: book.pages[1].textSlots[0].id, text: text)
        for _ in 0..<6 {
            let before = book.pages[1]
            shuffle(&book)
            #expect(book.pages[1].textSlots.contains { $0.text.string == "Our story" } && book.pages[1].photoSlots.count == 3)
            #expect(book.pages[1].photoSlots.map(\.frame) != before.photoSlots.map(\.frame) || book.pages[1].textSlots.map(\.frame) != before.textSlots.map(\.frame))
        }
    }

    @Test func shuffleLeavesALockedPage() {
        var book = Fixture.fixtureBook()
        book.pages[1].isLocked = true
        let copy = book
        shuffle(&book)
        #expect(book == copy)
    }

    // MARK: Pages of a design

    private func pages(_ template: StarterTemplate, for book: Book) -> [EditMutations.TemplatePage] {
        EditMutations.templatePages(of: template, for: book, engine: engine, preset: preset, contentsTitle: "Contents").pages
    }

    @Test func templatePagesKeepTheLookOfTheirDesign() {
        let book = Fixture.fixtureBook()
        for template in StarterTemplate.all {
            let items = pages(template, for: book)
            #expect(items.count > 2, "\(template.id)")
            #expect(Set(items.map(\.id)).count == items.count)
            for item in items {
                #expect(item.pages.count == (item.spread == nil ? 1 : 2), "\(template.id)")
                #expect(item.pages.map(\.spreadID).allSatisfy { $0 == item.spread?.id }, "\(template.id)")
                #expect(item.pages.allSatisfy { $0.role == .standard && $0.backgroundColorHex != nil }, "\(template.id)")
                #expect(item.pages.flatMap(\.textSlots).allSatisfy { !$0.text.fontName.isEmpty && $0.isLocked }, "\(template.id)")
                // Only p5 is not in the book yet, and it goes in once.
                let photos = item.spread.map { $0.photoSlots.map(\.photoID) } ?? item.pages.flatMap { $0.photoSlots.map(\.photoID) }
                #expect(photos.compactMap { $0 }.map(\.rawValue) == (photos.isEmpty ? [] : ["p5"]), "\(template.id)")
                if item.spread == nil { #expect(item.pages[0].photoSlots.allSatisfy { $0.isLocked }, "\(template.id)") }
            }
        }
    }

    @Test func templatePagesGoInWithTheirSpread() throws {
        var book = Fixture.fixtureBook()
        let item = try #require(StarterTemplate.all.lazy.flatMap { pages($0, for: book) }.first { $0.spread != nil })
        EditMutations.insertPages(item.pages, spread: item.spread, in: &book, beside: Fixture.page1ID, before: true)
        #expect(book.pages.map(\.id) == [Fixture.coverPageID] + item.pages.map(\.id) + [Fixture.page1ID, Fixture.page2ID])
        #expect(book.pages[1...2].map(\.half) == [.left, .right])
        #expect(book.spreads.map(\.id) == [item.id])
        // Both halves hold what the spread slices into, so a layout change starts from the same photo.
        #expect(book.pages[1].photoSlots == item.spread?.slice().left.photoSlots)
        #expect(book.pages[2].photoSlots == item.spread?.slice().right.photoSlots)
    }

    /// Ids are new each time: the same page can go in twice.
    @Test func theSamePageGoesInTwice() {
        var book = Fixture.fixtureBook()
        for _ in 0..<2 {
            let item = pages(StarterTemplate.all[0], for: book)[0]
            EditMutations.insertPages(item.pages, spread: item.spread, in: &book, beside: Fixture.page1ID, before: false)
        }
        let ids = book.pages.map(\.id) + book.pages.flatMap { $0.photoSlots.map(\.id) + $0.textSlots.map(\.id) }
        #expect(Set(ids).count == ids.count)
    }

    @Test func aBookHasOneContentsPage() {
        var book = Fixture.fixtureBook()
        func hasContents() -> Bool {
            StarterTemplate.all.flatMap { pages($0, for: book) }.flatMap(\.pages).flatMap(\.textSlots).contains { $0.isContents == true }
        }
        #expect(hasContents())
        book.pages[1].textSlots = [TextSlot(frame: .full, text: StyledText(string: "", pointSizeFactor: 0.02), isContents: true)]
        #expect(!hasContents())
    }
}
