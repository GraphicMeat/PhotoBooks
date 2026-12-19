import Foundation
import PhotoBookCore
import PhotoBookImport
import Testing
@testable import ModelLayer

/// Book-wide photo order (oldest/newest first): style flag, resequence, undo.
@MainActor
@Suite struct PhotoOrderModelTests {

    static let preset = PresetLibrary.preset(id: "blurb-small-square")!

    /// Id "o<N>" is taken N hours after the reference date: higher N = newer.
    private func orderBook() -> Book {
        let photos = (0..<12).map { index in
            PhotoRef(id: PhotoID(rawValue: "o\(index)"),
                     source: .file(bookmark: Data([UInt8(index)])),
                     // One orientation: the packer regroups mixed orientations
                     // inside an event by fit, which would blur the order check.
                     pixelWidth: 1600, pixelHeight: 1000,
                     captureDate: Date(timeIntervalSinceReferenceDate: Double(index) * 3600))
        }
        return BookEngine().makeBook(title: "Order Fixture", photos: photos,
                                     preset: Self.preset, style: .standard, seed: 1)
    }

    private func makeModel() -> (model: BookEditorModel, document: BookDocument, undo: UndoManager) {
        let document = BookDocument(book: orderBook())
        let model = BookEditorModel(document: document, photoKitProvider: PhotoKitProvider())
        let undoManager = UndoManager()
        model.undoManager = undoManager
        return (model, document, undoManager)
    }

    /// Interior photos page by page, each page sorted in `order`'s direction:
    /// slot order inside a page follows layout geometry, not capture date.
    private func interiorOrder(_ book: Book, _ order: PhotoOrder) -> [Int] {
        book.pages.filter { $0.role == .standard && $0.spreadID == nil }
            .flatMap { page in
                let ids = page.photoSlots.compactMap(\.photoID).map { Int($0.rawValue.dropFirst())! }
                return order == .oldestFirst ? ids.sorted() : ids.sorted(by: >)
            }
    }

    @Test func setBookPhotoOrderUpdatesStyleAndReordersPhotos() {
        let (model, document, _) = makeModel()
        #expect(model.bookPhotoOrder == .oldestFirst)
        let ascending = interiorOrder(document.book, .oldestFirst)
        #expect(ascending == ascending.sorted())

        model.setBookPhotoOrder(.newestFirst, seed: 3)

        #expect(model.bookPhotoOrder == .newestFirst)
        #expect(document.book.style.photoOrder == .newestFirst)
        let descending = interiorOrder(document.book, .newestFirst)
        #expect(descending == descending.sorted(by: >))
        #expect(Set(descending) == Set(ascending))
    }

    @Test func setBookPhotoOrderIsUndoable() {
        let (model, document, undo) = makeModel()
        let before = document.book
        model.setBookPhotoOrder(.newestFirst, seed: 3)
        #expect(document.book != before)
        #expect(undo.canUndo)
        undo.undo()
        #expect(document.book == before)
        #expect(model.bookPhotoOrder == .oldestFirst)
    }

    /// The cover photo also has an interior copy; a selected interior copy
    /// must follow its photo to the new interior slot, not jump to the cover.
    @Test func selectionFollowsInteriorPhotoNotCoverCopy() throws {
        let (model, document, _) = makeModel()
        let coverPhoto = try #require(document.book.pages.first?.photoSlots.first?.photoID)
        let interiorSlot = try #require(document.book.pages.filter { $0.role == .standard }
            .flatMap(\.photoSlots).first { $0.photoID == coverPhoto })
        model.tapPhotoSlot(interiorSlot.id)

        model.setBookPhotoOrder(.newestFirst, seed: 3)

        let page = try #require(document.book.pages.first { $0.id == model.selectedPageID })
        #expect(page.role == .standard)
        #expect(page.photoSlots.first { $0.id == model.selectedSlotID }?.photoID == coverPhoto)
    }

    /// The back cover is never resequenced, so its selection stays put.
    @Test func backCoverSelectionSurvivesOrderChange() throws {
        let (model, document, _) = makeModel()
        let backSlot = try #require(document.book.backCover?.photoSlots.first)
        model.tapPhotoSlot(backSlot.id)
        let pageBefore = model.selectedPageID

        model.setBookPhotoOrder(.newestFirst, seed: 3)

        #expect(model.selectedSlotID == backSlot.id)
        #expect(model.selectedPageID == pageBefore)
    }

    @Test func setBookPhotoOrderToCurrentValueIsNoOp() {
        let (model, document, undo) = makeModel()
        let before = document.book
        model.setBookPhotoOrder(.oldestFirst, seed: 3)
        #expect(document.book == before)
        #expect(!undo.canUndo)
    }
}
