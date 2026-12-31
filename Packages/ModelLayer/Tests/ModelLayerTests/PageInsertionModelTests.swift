import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import Testing
@testable import ModelLayer

@Suite @MainActor struct PageInsertionModelTests {

    private typealias Fixture = EditMutationsTests

    private func makeModel() -> (BookEditorModel, UndoManager) {
        let model = BookEditorModel(document: BookDocument(book: Fixture.fixtureBook()), photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, undo)
    }

    @Test func insertedPageIsShownAndUndoable() {
        let (model, undo) = makeModel()
        let before = model.book
        model.tapPhotoSlot(Fixture.slot1aID)
        model.insertPage(beside: Fixture.page2ID, before: true)
        #expect(model.book.pages.count == 4 && model.book.pages[2].isBlank)
        #expect(model.selectedPageID == model.book.pages[2].id && model.selectedSlotID == nil)
        undo.undo()
        #expect(model.book == before)
    }

    @Test func templatePageGoesIn() {
        let (model, _) = makeModel()
        let item = model.templatePages(of: StarterTemplate.all[0], contentsTitle: "Contents").pages[0]
        model.insertTemplatePage(item, beside: Fixture.page1ID, before: false)
        #expect(model.selectedPageID == item.pages[0].id)
        #expect(model.book.pages[2].id == item.pages[0].id)
    }

    /// Photo on an empty page: the tray waits, and the pick lands and stays selected.
    @Test(arguments: [false, true]) func emptyPageTakesAPhoto(withText: Bool) {
        let (model, _) = makeModel()
        model.insertPage(beside: Fixture.page1ID, before: false)
        let pageID = model.book.pages[2].id, photo = PhotoID(rawValue: "p5")
        model.addPhotoPlace(toPageID: pageID, withText: withText)
        #expect(model.isReplacing && model.selectedPageID == pageID)

        model.assignFromTray(photo)
        let page = model.book.pages[2]
        #expect(page.photoSlots.map(\.photoID) == [photo])
        #expect(page.textSlots.count == (withText ? 1 : 0))
        #expect(!model.isReplacing && model.selectedSlotID == page.photoSlots[0].id)
    }

    @Test func aPlaceOnAPageWithPhotosTakesAPhoto() {
        let (model, undo) = makeModel()
        model.addPhotoPlace(toPageID: Fixture.page1ID, withText: false)
        model.assignFromTray(PhotoID(rawValue: "p5"))
        #expect(model.book.pages[1].photoSlots.map(\.photoID?.rawValue) == ["p2", "p3", "p5"])
        #expect(model.selectedSlotID == model.book.pages[1].photoSlots[2].id)
        while undo.canUndo { undo.undo() }
        #expect(model.book == Fixture.fixtureBook())
    }

    @Test func photosMakeRoomForTextFromTheMenu() {
        let (model, undo) = makeModel()
        model.addTextPlace(toPageID: Fixture.page1ID)
        let page = model.book.pages[1]
        #expect(page.hasTextLayout && page.textSlots.count == 1 && page.photoSlots.count == 2)
        #expect(model.selectedPageID == page.id && model.selectedSlotID == nil)
        #expect(model.selectedTextSlotID == page.textSlots[0].id && model.textEditingContext == nil)
        undo.undo()
        #expect(model.book == Fixture.fixtureBook())
    }

    /// From the menu: the page is shown, and one undo brings its layout back.
    @Test func shuffleShowsThePageAndChangesIt() {
        let (model, undo) = makeModel()
        let before = model.book
        model.shuffleLayout(of: Fixture.page1ID)
        #expect(model.selectedPageID == Fixture.page1ID)
        #expect(model.book.pages[1].photoSlots.map(\.photoID) == before.pages[1].photoSlots.map(\.photoID))
        #expect(model.book.pages[1].photoSlots.map(\.frame) != before.pages[1].photoSlots.map(\.frame))
        undo.undo()
        #expect(model.book == before)
        model.selectPage(Fixture.coverPageID)
        #expect(!model.canTryAnotherSelectedLayout)
    }

    /// Two-page layouts exist for 1, 2, 3 and 5 photos: with 4 the menu entry would do nothing.
    @Test func shuffleOfATwoPagePhotoNeedsAnotherLayout() {
        for (count, canShuffle) in [(3, true), (4, false)] {
            var book = Fixture.fixtureBook()
            let spread = PhotoBookCore.Spread(origin: .template(id: "none"), photoSlots: (0..<count).map { _ in
                SpreadPhotoSlot(frame: .full, photoID: PhotoID(rawValue: "p2"), crop: .full)
            })
            book.spreads = [spread]
            for (index, half) in [(1, SpreadHalf.left), (2, .right)] {
                book.pages[index].spreadID = spread.id
                book.pages[index].half = half
            }
            let model = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
            #expect(model.canShuffleLayout(of: Fixture.page1ID) == canShuffle)
            #expect(!model.canShuffleLayout(of: Fixture.coverPageID))
        }
    }
}
