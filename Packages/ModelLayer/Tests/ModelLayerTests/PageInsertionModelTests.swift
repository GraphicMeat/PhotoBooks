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
}
