import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import PhotoBookRender
import Testing
@testable import ModelLayer

@Suite @MainActor struct TextPlacementTests {

    private func makeModel() -> (BookEditorModel, UndoManager) {
        let document = BookDocument(book: EditMutationsTests.fixtureBook())
        let model = BookEditorModel(document: document, photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, undo)
    }

    @Test func addTextSlotSelectsTheBoxAndOpensNothing() {
        let (model, _) = makeModel()
        let before = model.book.pages[1].textSlots.count
        model.addTextSlot(toPageID: EditMutationsTests.page1ID)

        #expect(model.book.pages[1].textSlots.count == before + 1)
        let newID = model.book.pages[1].textSlots.last!.id
        #expect(model.selectedTextSlotID == newID)
        #expect(model.selectedSlotID == nil)
        #expect(model.textEditingContext == nil)
        #expect(!model.selectedTextSlotIsLocked)
    }

    @Test func aLockedTextOpensNoEditorAndStays() throws {
        let (model, _) = makeModel()
        model.addTextSlot(toPageID: EditMutationsTests.page1ID)
        let id = try #require(model.selectedTextSlotID)
        #expect(model.canSetSelectedTextRole)
        model.toggleSelectedTextSlotLock()
        #expect(model.selectedTextSlotIsLocked)
        #expect(!model.canSetSelectedTextRole)
        model.beginTextEditing(id)
        #expect(model.textEditingContext == nil)
        // Still shown, so the page doesn't jump, but they do nothing.
        let locked = model.book
        #expect(model.selectedPageHasLockedText)
        model.applyTextLayout(try #require(model.textLayoutOptions.first))
        #expect(model.book == locked)
        model.removeSelectedTextSlot()
        #expect(model.selectedTextSlotID == id)
        #expect(model.book.pages[1].textSlots.contains { $0.id == id })

        model.toggleSelectedTextSlotLock()
        model.beginTextEditing(id)
        #expect(model.textEditingContext != nil)
        model.removeSelectedTextSlot()
        #expect(model.selectedTextSlotID == nil)
    }

    /// Sample text of a template: the editor opens empty, and closing it empty keeps the sample.
    @Test func sampleTextGivesWayToTheUsersOwn() throws {
        let document = BookDocument(book: BookEngine().makeBook(
            title: "", photos: [], preset: PresetLibrary.all()[0], template: StarterTemplate.all[0], seed: 1, contentsTitle: "Contents"))
        let model = BookEditorModel(document: document, photoKitProvider: PhotoKitProvider())
        let title = document.book.pages[0].textSlots[0], context = try #require(model.textEditorContext(forSlot: title.id))
        #expect(title.isPlaceholder && context.text.string.isEmpty)

        model.commitText(context, text: context.text)
        #expect(document.book.pages[0].textSlots[0] == title)

        var text = context.text
        text.string = "Everything We Saw on Our Very Long Way Around the Whole of the Baltic Sea"
        model.commitText(context, text: text)
        let slot = document.book.pages[0].textSlots[0]
        #expect(slot.text.string == text.string && !slot.isPlaceholder)
        #expect(!Preflight.textOverflows(slot, trimSize: model.preset.trimSize, style: document.book.style))
    }

    /// The layouts and page actions shown belong to the page of the selected text.
    @Test func selectingATextSelectsItsPageAndAnotherPageDropsIt() {
        let (model, _) = makeModel()
        model.selectPage(EditMutationsTests.page1ID)
        model.tapTextSlot(EditMutationsTests.page2TextID)
        #expect(model.selectedPageID == EditMutationsTests.page2ID)
        model.selectPage(EditMutationsTests.page1ID)
        #expect(model.selectedTextSlotID == nil)
    }

    @Test func addTextIsUndoable() {
        let (model, undo) = makeModel()
        model.addTextSlot(toPageID: EditMutationsTests.page1ID)
        #expect(model.book.pages[1].textSlots.count == 1)
        undo.undo()
        #expect(model.book.pages[1].textSlots.count == 0)
    }

    @Test func setTextSlotFrameMovesAndLocks() {
        let (model, _) = makeModel()
        let target = NormRect(x: 0.1, y: 0.6, width: 0.3, height: 0.12)
        model.setTextSlotFrame(EditMutationsTests.page2TextID, to: target)

        let loc = EditMutations.locateTextSlot(EditMutationsTests.page2TextID, in: model.book)!
        let slot = model.book.page(at: loc.page)!.textSlots[loc.slotIndex]
        #expect(slot.frame == target)
        #expect(slot.isLocked)
    }

    @Test func removeSelectedTextSlotDeletesAndClearsSelection() {
        let (model, _) = makeModel()
        model.tapTextSlot(EditMutationsTests.page2TextID)
        #expect(model.selectedTextSlotID == EditMutationsTests.page2TextID)

        model.removeSelectedTextSlot()

        #expect(EditMutations.locateTextSlot(EditMutationsTests.page2TextID, in: model.book) == nil)
        #expect(model.selectedTextSlotID == nil)
    }

    @Test func canAddTextGatedToStandardPage() {
        let (model, _) = makeModel()
        model.selectPage(EditMutationsTests.coverPageID)      // cover
        #expect(model.canAddTextToSelectedPage == false)
        model.selectPage(EditMutationsTests.page1ID)          // standard
        #expect(model.canAddTextToSelectedPage == true)
    }

    @Test func reshufflePreservesLockedTextBox() {
        let (model, _) = makeModel()
        model.addTextSlot(toPageID: EditMutationsTests.page1ID)
        let id = model.book.pages[1].textSlots.last!.id
        let placed = NormRect(x: 0.1, y: 0.7, width: 0.3, height: 0.1)
        model.setTextSlotFrame(id, to: placed)

        model.reshuffleBook()

        let loc = EditMutations.locateTextSlot(id, in: model.book)
        #expect(loc != nil)                                   // survived reshuffle
        let slot = model.book.page(at: loc!.page)!.textSlots[loc!.slotIndex]
        #expect(slot.frame == placed)                         // untouched
    }

    // MARK: Text pages and text layouts

    @Test func addTextPageSelectsItAndItsBox() throws {
        let (model, undo) = makeModel()
        model.selectPage(EditMutationsTests.page1ID)
        let before = model.book
        model.addTextPage()

        #expect(model.book.pages.count == before.pages.count + 1)
        let page = model.book.pages[2]
        #expect(model.selectedPageID == page.id)
        #expect(model.selectedTextSlotID == page.textSlots.first?.id)
        #expect(model.textEditingContext == nil)
        model.beginTextEditing(try #require(model.selectedTextSlotID))
        #expect(model.textEditingContext?.isLongText == true)
        undo.undo()
        #expect(model.book == before)
    }

    @Test func captionsKeepTheShortEditor() {
        let (model, _) = makeModel()
        model.addTextSlot(toPageID: EditMutationsTests.page1ID)
        model.beginTextEditing(model.selectedTextSlotID!)
        #expect(model.textEditingContext?.isLongText == false)
    }

    @Test func textLayoutsStayOfferedOnceThePageHasText() throws {
        let (model, _) = makeModel()
        model.selectPage(EditMutationsTests.page1ID)
        let layout = try #require(model.textLayoutOptions.first)
        model.applyTextLayout(layout)
        #expect(model.book.pages[1].textSlots.map(\.frame) == layout.textSlotFrames)
        #expect(model.layoutOptionsByCount.isEmpty)        // photo layouts would squeeze the text
        #expect(model.textLayoutOptions.count > 5)
    }

    @Test func edgeStyleChangeKeepsWrittenTextInPlace() throws {
        let (model, _) = makeModel()
        model.selectPage(EditMutationsTests.page1ID)
        model.applyTextLayout(try #require(model.textLayoutOptions.last { $0.textRoles == [.title, .body] }))
        let slots = model.book.pages[1].textSlots
        model.setBookEdgeStyle(.tiled)
        #expect(model.book.pages[1].textSlots == slots)
    }

    @Test func deleteSelectedPageSelectsItsNeighbor() {
        let (model, _) = makeModel()
        model.selectPage(EditMutationsTests.coverPageID)
        #expect(!model.canDeleteSelectedPage)
        model.selectPage(EditMutationsTests.page2ID)       // last page
        #expect(model.canDeleteSelectedPage)
        model.deleteSelectedPage()
        #expect(model.selectedPageID == EditMutationsTests.page1ID)
        #expect(!model.book.pages.contains { $0.id == EditMutationsTests.page2ID })
    }

    // MARK: Fitting photos and text

    @Test func writingLongTextFitsThePageInOneUndoStep() throws {
        var book = EditMutationsTests.fixtureBook()
        for i in book.pages[1].photoSlots.indices { book.pages[1].photoSlots[i].isLocked = false }
        let model = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        model.selectPage(EditMutationsTests.page1ID)
        #expect(!model.canFitSelectedPageText)
        undo.beginUndoGrouping()
        model.applyTextLayout(try #require(model.textLayoutOptions.first { $0.textRoles == [.body] }))
        undo.endUndoGrouping()
        #expect(model.canFitSelectedPageText && model.selectedPageFitsText)

        let before = model.book
        let slot = model.book.pages[1].textSlots[0]
        var text = slot.text
        text.string = Array(repeating: "The night train to the coast left at nine.", count: 30).joined(separator: " ")
        undo.beginUndoGrouping()
        model.commitText(TextEditorContext(target: .slot(slot.id), text: slot.text), text: text)
        undo.endUndoGrouping()
        #expect(model.book.pages[1].photoSlots.map(\.frame) != before.pages[1].photoSlots.map(\.frame))
        model.runPreflightNow()
        #expect(!model.preflightIssues.contains { $0.kind == .textOverflow(pageID: EditMutationsTests.page1ID) })
        undo.undo()
        #expect(model.book == before)

        // Off: the page stays as the user made it.
        undo.groupsByEvent = true
        model.setSelectedPageFitsText(false)
        model.commitText(TextEditorContext(target: .slot(slot.id), text: slot.text), text: text)
        #expect(!model.selectedPageFitsText)
        #expect(model.book.pages[1].photoSlots == before.pages[1].photoSlots)
        model.setSelectedPageFitsText(true)
        #expect(model.book.pages[1].photoSlots != before.pages[1].photoSlots)
    }

    // MARK: Contents page

    @Test func contentsPageUpdatesItselfInTheSameUndoStep() throws {
        let (model, undo) = makeModel()
        // One undo group per user action, as separate clicks give in the app.
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(!model.canAddContentsPage)                 // no chapter to list yet
        model.selectPage(EditMutationsTests.page1ID)
        model.applyTextLayout(try #require(model.textLayoutOptions.last { $0.textRoles.contains(.title) }))
        let title = try #require(model.book.pages[1].textSlots.first)
        model.commitText(TextEditorContext(target: .slot(title.id), text: title.text),
                         text: StyledText(string: "Rides", pointSizeFactor: 0.05))
        #expect(model.canAddContentsPage)
        model.addContentsPage(title: "Contents")
        #expect(!model.canAddContentsPage)
        #expect(model.selectedPageID == model.book.pages[1].id)
        let slotID = try #require(model.book.pages[1].textSlots.last?.id)
        #expect(model.textEditorContext(forSlot: slotID)?.isAutomatic == true)
        #expect(model.book.pages[1].textSlots.last?.text.string == "2\u{2003}Rides")

        undo.endUndoGrouping()

        let before = model.book
        undo.beginUndoGrouping()
        model.addTextPage()                                // lands before the chapter
        undo.endUndoGrouping()
        #expect(model.book.pages[1].textSlots.last?.text.string == "3\u{2003}Rides")
        undo.undo()
        #expect(model.book == before)
    }
}
