import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import PhotoBookRender
import Testing
@testable import ModelLayer

/// The spine title is a styled text run like any other: it opens in
/// a sheet with its font, size, color and alignment.
@MainActor
@Suite struct SpineEditingModelTests {

    private func makeModel() -> (model: BookEditorModel, document: BookDocument, undo: UndoManager) {
        let document = BookDocument(book: EditMutationsTests.fixtureBook())
        let model = BookEditorModel(document: document, photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, document, undo)
    }

    @Test func beginSpineEditingSeedsTheEditorWithTheResolvedSpineText() throws {
        let (model, document, _) = makeModel()
        model.beginSpineEditing()
        let context = try #require(model.spineEditingContext)
        #expect(context.text == ExportPlan.spineText(for: document.book, preset: model.preset))
        #expect(context.text.string == document.book.title)
    }

    @Test func committingTheSpineWritesTheTitleAndTheStyleAndIsUndoable() {
        let (model, document, undo) = makeModel()
        let before = document.book
        model.beginSpineEditing()
        model.commitSpine(StyledText(string: "Camber Sands", fontName: "Futura-Medium", pointSizeFactor: 0.04,
                                     colorHex: "#FF0000", alignment: .leading))
        #expect(document.book.title == "Camber Sands")
        #expect(document.book.spineStyle == TextStyle(fontName: "Futura-Medium",
                                                      pointSizeFactor: 0.04,
                                                      colorHex: "#FF0000",
                                                      alignment: .leading))
        undo.undo()
        #expect(document.book == before)
    }
}
