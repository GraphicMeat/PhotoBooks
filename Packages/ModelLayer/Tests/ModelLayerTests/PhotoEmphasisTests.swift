import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import Testing
@testable import ModelLayer

@MainActor
@Suite struct PhotoEmphasisTests {

    private func makeModel() -> (BookEditorModel, UndoManager) {
        let document = BookDocument(book: EditMutationsTests.fixtureBook())
        let model = BookEditorModel(document: document, photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, undo)
    }

    /// Select the first photo slot that has a bound photo.
    private func selectFirstPhoto(_ model: BookEditorModel) -> PhotoID {
        for page in model.book.pages {
            for slot in page.photoSlots where slot.photoID != nil {
                model.tapPhotoSlot(slot.id)
                return slot.photoID!
            }
        }
        fatalError("fixture has no bound photo")
    }

    private func userWeight(_ model: BookEditorModel, _ id: PhotoID) -> Int? {
        model.book.photoLibrary.first { $0.id == id }?.userWeight
    }

    @Test func biggerRaisesUserWeightByOne() {
        let (model, _) = makeModel()
        let id = selectFirstPhoto(model)
        let start = model.selectedPhotoWeight!
        model.makeSelectedPhotoBigger()
        #expect(userWeight(model, id) == min(start + 1, ImportanceWeight.maxWeight))
    }

    @Test func smallerLowersButNeverBelowOne() {
        let (model, _) = makeModel()
        let id = selectFirstPhoto(model)
        for _ in 0..<(ImportanceWeight.maxWeight + 2) { model.makeSelectedPhotoSmaller() }
        #expect(userWeight(model, id) == 1)
    }

    @Test func makeKeyIsRepeatableAndCapsAtMaxWeight() {
        let (m, _) = makeModel()
        let pid = selectFirstPhoto(m)
        for _ in 0..<10 { m.makeSelectedPhotoKey() }
        #expect(userWeight(m, pid) == ImportanceWeight.maxWeight)
    }

    @Test func weightChangeIsOneUndoStep() {
        let (model, undo) = makeModel()
        let id = selectFirstPhoto(model)
        let before = userWeight(model, id)
        model.makeSelectedPhotoBigger()
        #expect(userWeight(model, id) != before)
        undo.undo()
        #expect(userWeight(model, id) == before)
    }

    @Test func canGrowAndCanShrinkReflectBounds() {
        let (model, _) = makeModel()
        _ = selectFirstPhoto(model)
        for _ in 0..<(ImportanceWeight.maxWeight + 2) { model.makeSelectedPhotoSmaller() }
        #expect(model.selectedPhotoCanShrink == false)
        #expect(model.selectedPhotoCanGrow == true)
    }

    @Test func weightMutationWithNoSelectionIsNoOp() {
        let (model, undo) = makeModel()
        let before = model.book
        model.makeSelectedPhotoBigger()   // nothing selected
        #expect(model.book == before)
        #expect(undo.canUndo == false)
    }

    // MARK: Make key on an engine-made book

    private func makeEngineModel(photoCount: Int = 18) -> BookEditorModel {
        let photos = (0..<photoCount).map { i in
            PhotoRef(id: PhotoID(rawValue: "p\(i)"),
                     source: .file(bookmark: Data()),
                     pixelWidth: i.isMultiple(of: 2) ? 4000 : 3000,
                     pixelHeight: i.isMultiple(of: 2) ? 3000 : 4000,
                     captureDate: Date(timeIntervalSince1970: TimeInterval(i)))
        }
        let book = BookEngine().makeBook(title: "T", photos: photos,
                                         preset: PresetLibrary.preset(id: "blurb-small-square")!,
                                         style: .standard, seed: 1)
        return BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
    }

    /// Selects the page's second photo (a photo opening its page never moves)
    /// on the first interior page holding at least `minimum` photos.
    private func selectCompanionedPhoto(_ model: BookEditorModel, minimum: Int = 3) -> (page: UUID, photo: PhotoID) {
        let page = model.book.pages.first { $0.role == .standard && $0.photoSlots.count >= minimum }!
        let slot = page.photoSlots[1]
        model.tapPhotoSlot(slot.id)
        return (page.id, slot.photoID!)
    }

    private func page(_ model: BookEditorModel, _ id: UUID) -> Page {
        model.book.pages.first { $0.id == id }!
    }

    private func placedPhotos(_ model: BookEditorModel) -> Set<PhotoID> {
        Set(model.book.pages.flatMap { $0.photoSlots.compactMap(\.photoID) })
    }

    @Test func firstKeyPressShrinksThePageAndStaysOnIt() {
        let model = makeEngineModel()
        let (pageID, photo) = selectCompanionedPhoto(model)
        let before = page(model, pageID).photoSlots.count

        model.makeSelectedPhotoKey()

        #expect(page(model, pageID).photoSlots.count < before)
        #expect(model.selectedPageID == pageID)
        #expect(page(model, pageID).photoSlots.first { $0.id == model.selectedSlotID }?.photoID == photo)
    }

    @Test func everyKeyPressShrinksThePageUntilThePhotoIsAlone() {
        let model = makeEngineModel()
        let (pageID, photo) = selectCompanionedPhoto(model)
        let placed = placedPhotos(model)

        var count = page(model, pageID).photoSlots.count
        while count > 1 {
            #expect(model.selectedPhotoCanBecomeKey)
            model.makeSelectedPhotoKey()
            let now = page(model, pageID).photoSlots.count
            #expect(now < count)
            #expect(model.selectedPageID == pageID)
            #expect(page(model, pageID).photoSlots.contains { $0.photoID == photo })
            count = now
        }
        #expect(!model.selectedPhotoCanBecomeKey)
        #expect(placedPhotos(model) == placed)
    }

    @Test func keyPressLeavesEarlierPagesAlone() {
        let model = makeEngineModel(photoCount: 30)
        let target = model.book.pages.lastIndex { $0.role == .standard && $0.photoSlots.count >= 3 }!
        let earlier = Array(model.book.pages[..<target])
        model.tapPhotoSlot(model.book.pages[target].photoSlots[1].id)

        model.makeSelectedPhotoKey()

        #expect(Array(model.book.pages[..<target]) == earlier)
    }

    /// The cover duplicates the lead photo; following the photo must not land there.
    @Test func keyOnLeadPhotoStaysOnItsInteriorPage() {
        let model = makeEngineModel()
        let pageID = model.book.pages.first { $0.role == .standard }!.id
        let before = page(model, pageID).photoSlots.count
        model.tapPhotoSlot(page(model, pageID).photoSlots[0].id)

        model.makeSelectedPhotoKey()

        #expect(model.selectedPageID == pageID)
        #expect(page(model, pageID).photoSlots.count < before)
    }

    /// Same trap for the density buttons, which also follow the photo.
    @Test func densityChangeOnLeadPhotoStaysOffTheCover() {
        let model = makeEngineModel()
        let pageID = model.book.pages.first { $0.role == .standard }!.id
        model.tapPhotoSlot(page(model, pageID).photoSlots[0].id)

        model.decreaseSelectedPageDensity()

        #expect(model.selectedPageID == pageID)
    }

    @Test func keyPressIsOneUndoStep() {
        let model = makeEngineModel()
        let undo = UndoManager()
        model.undoManager = undo
        let before = model.book
        _ = selectCompanionedPhoto(model)

        model.makeSelectedPhotoKey()
        #expect(model.book != before)
        undo.undo()
        #expect(model.book == before)
    }

    @Test func keyIsUnavailableWhereAPressCouldNotChangeThePage() {
        // Cover photo: nothing to shrink.
        let onCover = makeEngineModel()
        onCover.tapPhotoSlot(onCover.book.pages[0].photoSlots[0].id)
        #expect(!onCover.selectedPhotoCanBecomeKey)

        // Locked page: reflow skips it.
        let onLocked = makeEngineModel()
        let (pageID, _) = selectCompanionedPhoto(onLocked)
        #expect(onLocked.selectedPhotoCanBecomeKey)
        onLocked.togglePageLock(pageID)
        #expect(!onLocked.selectedPhotoCanBecomeKey)
    }
}
