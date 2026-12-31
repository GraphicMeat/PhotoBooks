import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import Testing
@testable import ModelLayer

/// A photo across the fold acts as one photo in the editor.
@MainActor
@Suite struct SpreadPhotoModelTests {

    private let p5 = PhotoID(rawValue: "p5")

    private func makeModel() -> (model: BookEditorModel, left: UUID, right: UUID, undo: UndoManager) {
        let spread = Spread(origin: .template(id: "test"), photoSlots: [
            SpreadPhotoSlot(frame: NormRect(x: 0.2, y: 0, width: 0.8, height: 0.5), photoID: PhotoID(rawValue: "p2"))])
        let halves = spread.slice()
        var book = EditMutationsTests.fixtureBook()
        book.spreads = [spread]
        for (index, slots, half) in [(1, halves.left, SpreadHalf.left), (2, halves.right, .right)] {
            book.pages[index].photoSlots = slots.photoSlots
            book.pages[index].spreadID = spread.id
            book.pages[index].half = half
        }
        let model = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, halves.left.photoSlots[0].id, halves.right.photoSlots[0].id, undo)
    }

    private func photos(_ model: BookEditorModel) -> [PhotoID?] {
        model.book.pages[1...2].flatMap(\.photoSlots).map(\.photoID)
    }

    @Test func replacingFromTheTrayChangesBothPagesInOneUndoStep() {
        let (model, _, right, undo) = makeModel()
        let before = model.book
        model.tapPhotoSlot(right)
        model.beginReplaceSelectedPhoto()
        model.assignFromTray(p5)
        #expect(photos(model) == [p5, p5])
        undo.undo()
        #expect(model.book == before)
    }

    @Test func aNewPhotoFromTheLibraryChangesBothPages() {
        let (model, left, _, _) = makeModel()
        model.tapPhotoSlot(left)
        model.beginReplaceSelectedPhoto()
        model.addLibraryPhotos([EditMutationsTests.photo("new", width: 900, height: 600)])
        #expect(photos(model) == [PhotoID(rawValue: "new"), PhotoID(rawValue: "new")])
    }

    @Test func tappingTheOtherHalfTapsTheSamePhoto() {
        let (model, left, right, _) = makeModel()
        model.tapPhotoSlot(left)
        model.tapPhotoSlot(right)
        #expect(model.selectedSlotID == nil)
        let before = model.book
        model.tapPhotoSlot(left)
        model.beginReplaceSelectedPhoto()
        model.tapPhotoSlot(right)
        #expect(!model.isReplacing)
        #expect(model.book == before)
    }

    @Test func theCropEditorShowsTheWholePhoto() throws {
        let (model, left, right, _) = makeModel()
        for slot in [left, right] {
            let context = try #require(model.cropEditorContext(forSlot: slot))
            // 1.6 pages wide, half a page high; both pages square.
            #expect(abs(context.slotAspect - 3.2) < 1e-9)
            #expect(context.baseCrop == .full)
        }
    }
}
