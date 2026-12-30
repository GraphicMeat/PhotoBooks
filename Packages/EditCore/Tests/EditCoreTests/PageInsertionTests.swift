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

    @Test func aPhotoPlaceGoesOnEmptyPagesOnly() {
        var book = Fixture.fixtureBook()
        let copy = book
        EditMutations.addPhotoPlace(in: &book, pageID: Fixture.page1ID, slotID: UUID(), withText: true, engine: engine, preset: preset)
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
