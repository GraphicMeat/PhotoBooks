import EditCore
import Foundation
import PhotoBookCore
import PhotoBookImport
import Testing
@testable import ModelLayer

/// Typing on the page and the format panel.
@Suite @MainActor struct TypingTests {
    private let id = EditMutationsTests.page2TextID

    private func makeModel(_ string: String = "One two three") -> (BookEditorModel, UndoManager) {
        var book = EditMutationsTests.fixtureBook()
        book.pages[2].textSlots[0].text.string = string
        let model = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
        let undo = UndoManager()
        model.undoManager = undo
        return (model, undo)
    }

    private func text(_ model: BookEditorModel) -> StyledText { model.book.pages[2].textSlots[0].text }

    @Test func typingReachesTheBookWhenItEndsInOneUndoStep() {
        let (model, undo) = makeModel()
        let before = model.book
        model.beginTextEditing(id)
        #expect(model.selectedTextSlotID == id && model.selectedPageID == EditMutationsTests.page2ID)
        #expect(model.typing?.selection == 13..<13)
        model.insertText("!", in: 13..<13)
        model.insertText("?", in: 14..<14)
        #expect(model.book == before)
        model.deselectSlots()
        #expect(text(model).string == "One two three!?" && model.typing == nil)
        undo.undo()
        #expect(model.book == before)
    }

    @Test func lookingAtATextChangesNothing() {
        let (model, undo) = makeModel()
        let before = model.book
        model.beginTextEditing(id)
        model.endTextEditing()
        #expect(model.book == before && !undo.canUndo)
    }

    /// Any other change to the book, and leaving the page, keep the last words.
    @Test func otherActionsEndTyping() {
        for action: (BookEditorModel) -> Void in [
            { $0.reshuffleBook(seed: 1) }, { $0.selectPage(EditMutationsTests.page1ID) }, { $0.tapPhotoSlot(EditMutationsTests.slot1aID) },
            { $0.tapTextSlot(EditMutationsTests.coverTextID) }, { $0.beginSpineEditing() },
        ] {
            let (model, _) = makeModel()
            model.beginTextEditing(id)
            model.insertText("Hello", in: 0..<13)
            action(model)
            #expect(model.typing == nil)
            #expect(model.book.pages.contains { $0.textSlots.contains { $0.text.string == "Hello" } })
        }
    }

    @Test func cancelPutsTheOldTextBack() {
        let (model, _) = makeModel()
        model.beginTextEditing(id)
        model.insertText("Hello", in: 0..<13)
        model.saveTyping()
        #expect(text(model).string == "Hello" && model.typing != nil)
        model.cancelTextEditing()
        #expect(text(model).string == "One two three" && model.typing == nil)
    }

    @Test func undoOfTheTextBeingTypedEndsTyping() {
        let (model, undo) = makeModel()
        model.beginTextEditing(id)
        model.insertText("Hello", in: 0..<13)
        model.saveTyping()
        model.checkTyping()
        #expect(model.typing != nil)
        undo.undo()
        model.checkTyping()
        #expect(model.typing == nil && text(model).string == "One two three")
    }

    @Test func aLookGoesToTheSelectedLetters() {
        let (model, _) = makeModel()
        model.beginTextEditing(id)
        model.selectText(4..<7)
        model.changeFormat { $0.isBold = true }
        #expect(model.selectedFormat.isBold == true)
        #expect(text(model).spans == [TextSpan(4..<7, TextFormat(isBold: true))])
        model.selectText(0..<3)
        #expect(model.selectedFormat.isBold == nil)
        #expect(model.typing?.text.string == "One two three")
    }

    @Test func aLookChosenAtTheCursorGoesToWhatIsTypedNext() {
        let (model, _) = makeModel()
        model.beginTextEditing(id)
        model.changeFormat { $0.isItalic = true }
        #expect(model.selectedFormat.isItalic == true && model.typing?.text.spans == nil)
        model.insertText("s", in: 13..<13)
        model.insertText("!", in: 14..<14)
        #expect(model.typing?.text.spans == [TextSpan(13..<15, TextFormat(isItalic: true))])
        // The paragraph around the cursor changes at once.
        model.changeFormat { $0.alignment = .center }
        #expect(text(model).alignment == .center)
        // Moving the cursor drops a look nobody typed with.
        model.changeFormat { $0.isBold = true }
        model.selectText(2..<2)
        #expect(model.selectedFormat.isBold == nil)
    }

    @Test func aSelectedBoxChangesAsAWhole() {
        let (model, undo) = makeModel()
        let before = model.book
        model.tapTextSlot(id)
        model.changeFormat { $0.isBold = true; $0.sizeScale = 2 }
        #expect(text(model).format == TextFormat(isBold: true) && text(model).spans == nil)
        #expect(abs(text(model).pointSizeFactor - 0.08) < 1e-9 && model.selectedFormat.sizeScale == 1)
        undo.undo()
        #expect(model.book == before)
        model.toggleSelectedTextSlotLock()
        model.changeFormat { $0.isItalic = true }
        model.setSelectedDropCap(true)
        #expect(text(model).format == nil && text(model).hasDropCap == nil)
    }

    @Test func aStyleTakesTheLookOfTheBox() {
        let (model, _) = makeModel()
        model.tapTextSlot(id)
        #expect(!model.selectedTextDiffersFromRole)         // follows no style
        model.setSelectedTextRole(.caption)
        #expect(!model.selectedTextDiffersFromRole)
        model.beginTextEditing(id)
        model.changeFormat { $0.alignment = .trailing }
        #expect(model.selectedTextDiffersFromRole)
        model.updateRoleFromSelectedText()
        #expect(model.typing != nil && !model.selectedTextDiffersFromRole)
        #expect(model.textStyle(.caption).alignment == .trailing)
    }

    /// While typing, Undo goes back burst by burst, looks included.
    @Test func undoWhileTypingTakesBackOneStepAtATime() throws {
        let (model, _) = makeModel()
        model.beginTextEditing(id)
        let undo = try #require(model.typing?.undo)
        for (index, letter) in " four".enumerated() { model.insertText(String(letter), in: (13 + index)..<(13 + index)) }
        model.selectText(0..<3)
        model.changeFormat { $0.isBold = true }
        model.selectText(18..<18)
        model.insertText("!", in: 18..<18)
        model.insertText("", in: 18..<19)

        undo.undo()
        #expect(model.typing?.text.string == "One two three four" && model.typing?.text.spans != nil)
        undo.undo()
        #expect(model.typing?.text.string == "One two three four" && model.typing?.text.spans == nil)
        #expect(model.typing?.selection == 0..<3)
        undo.undo()
        #expect(model.typing?.text.string == "One two three" && !undo.canUndo)
        undo.redo()
        undo.redo()
        #expect(model.typing?.text.spans == [TextSpan(0..<3, TextFormat(isBold: true))])
        model.endTextEditing()
        #expect(text(model).string == "One two three four" && text(model).spans?.count == 1)
    }
}
