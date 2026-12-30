import Foundation
import PhotoBookCore
import Testing
@testable import EditCore

@Suite struct TextPageMutationTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-small-square")!
    private typealias Fixture = EditMutationsTests

    private func apply(_ roles: [TextRole], to pageID: UUID, in book: inout Book) {
        let layout = engine.textLayouts(for: pageID, in: book, preset: preset)
            .first { $0.textRoles == roles }!
        EditMutations.applyAlternative(in: &book, candidate: layout, pageID: pageID,
                                       pageSize: preset.trimSize)
    }

    private func page(_ id: UUID, in book: Book) -> Page { book.pages.first { $0.id == id }! }

    @Test func addTextPageInsertsAProtectedFullTextPageAfterThePage() {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        #expect(book.pages.map(\.id) == [Fixture.coverPageID, Fixture.page1ID, id, Fixture.page2ID])
        let slot = page(id, in: book).textSlots[0]
        #expect(page(id, in: book).textSlots.count == 1)
        #expect(slot.text.string.isEmpty && slot.isTopAligned == true)
        #expect(slot.isLocked)      // a rebuild must not swallow the page
    }

    @Test func addTextPageNeverSplitsASpread() {
        var book = Fixture.fixtureBook()
        let spreadID = UUID()
        book.pages[1].spreadID = spreadID; book.pages[1].half = .left
        book.pages[2].spreadID = spreadID; book.pages[2].half = .right
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        #expect(book.pages.last?.id == id)
    }

    @Test func writtenTextFollowsItsRoleBetweenLayouts() {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id,
                              text: StyledText(string: "Long story", fontName: "Georgia",
                                               pointSizeFactor: 0.03))
        apply([.title, .body], to: id, in: &book)
        #expect(page(id, in: book).textSlots.map(\.text.string) == ["", "Long story"])
        #expect(page(id, in: book).textSlots[1].text.fontName == "Georgia")
        // A title keeps its place next to photos too, and still names a chapter.
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id,
                              text: StyledText(string: "Rides", pointSizeFactor: 0.05))
        #expect(page(id, in: book).chapterTitle == "Rides")
        apply([.title, .body], to: id, in: &book)
        #expect(page(id, in: book).textSlots.map(\.text.string) == ["Rides", "Long story"])
    }

    @Test func captionMovedIntoABodyBoxTakesBodyStyle() {
        var book = Fixture.fixtureBook()
        EditMutations.addTextSlot(in: &book, pageID: Fixture.page1ID)
        apply([.body], to: Fixture.page1ID, in: &book)
        let page = page(Fixture.page1ID, in: book)
        #expect(page.textSlots[0].text.string == "Text")
        #expect(page.textSlots[0].text.style == TextRole.body.style(pageHeight: preset.trimSize.height))
        #expect(page.photoSlots.map(\.photoID) == [PhotoID(rawValue: "p2"), PhotoID(rawValue: "p3")])
    }

    @Test func deletePageReturnsPhotosToTheTray() {
        var book = Fixture.fixtureBook()
        EditMutations.deletePage(in: &book, pageID: Fixture.page1ID)
        #expect(book.pages.map(\.id) == [Fixture.coverPageID, Fixture.page2ID])
        #expect(EditMutations.unplacedPhotoIDs(in: book).contains(PhotoID(rawValue: "p2")))
    }

    @Test func deletePageLeavesCoverAndSpreadsAlone() {
        var book = Fixture.fixtureBook()
        book.pages[1].spreadID = UUID()
        let copy = book
        EditMutations.deletePage(in: &book, pageID: Fixture.coverPageID)
        EditMutations.deletePage(in: &book, pageID: Fixture.page1ID)
        #expect(book == copy)
    }

    @Test func contentsBoxStaysAContentsBoxInAnotherLayout() {
        var book = Fixture.fixtureBook()
        book.pages[1] = Page(id: Fixture.page1ID, origin: .template(id: "x"), textSlots: [
            TextSlot(frame: .full, text: StyledText(string: "1 Rides", pointSizeFactor: 0.02),
                     isTopAligned: true, isContents: true)])
        apply([.title, .body], to: Fixture.page1ID, in: &book)
        #expect(page(Fixture.page1ID, in: book).textSlots.map(\.isContents) == [nil, true])
    }
}
