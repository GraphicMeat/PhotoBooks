import Foundation
import PhotoBookCore
import Testing
@testable import EditCore

@Suite struct TextSlotMutationTests {

    @Test func addTextSlotAppendsLockedDefaultBox() {
        var book = EditMutationsTests.fixtureBook()
        let before = book.pages[1].textSlots.count       // page1: 0 text slots
        let id = UUID()
        EditMutations.addTextSlot(in: &book, pageID: EditMutationsTests.page1ID, id: id)

        #expect(book.pages[1].textSlots.count == before + 1)
        let slot = book.pages[1].textSlots.last!
        #expect(slot.id == id)
        #expect(slot.isLocked)                            // pinned freeform overlay
        #expect(slot.text.string == "Text")
        #expect(slot.frame.width > 0 && slot.frame.height > 0)
    }

    @Test(arguments: ["#FFFFFF": "#000000", "#000000": "#FFFFFF"])
    func newTextReadsOnThePageBackground(background: String, ink: String) {
        var book = EditMutationsTests.fixtureBook()
        book.pages[1].backgroundColorHex = background
        EditMutations.addTextSlot(in: &book, pageID: EditMutationsTests.page1ID)
        #expect(book.pages[1].textSlots.last?.text.colorHex == ink)
    }

    @Test func addTextSlotNoOpForUnknownPage() {
        var book = EditMutationsTests.fixtureBook()
        let copy = book
        EditMutations.addTextSlot(in: &book, pageID: UUID(), id: UUID())
        #expect(book == copy)
    }

    @Test func setTextFrameMovesAndKeepsLocked() {
        var book = EditMutationsTests.fixtureBook()
        let target = NormRect(x: 0.10, y: 0.60, width: 0.30, height: 0.12)
        EditMutations.setTextFrame(in: &book, slotID: EditMutationsTests.page2TextID, frame: target)

        let loc = EditMutations.locateTextSlot(EditMutationsTests.page2TextID, in: book)!
        let slot = book.page(at: loc.page)!.textSlots[loc.slotIndex]
        #expect(slot.frame == target)
        #expect(slot.isLocked)
    }

    @Test func setTextFrameNoOpForUnknownSlot() {
        var book = EditMutationsTests.fixtureBook()
        let copy = book
        EditMutations.setTextFrame(in: &book, slotID: UUID(), frame: .full)
        #expect(book == copy)
    }

    /// Rokas, 2026-12-31: a locked text can't be changed or moved.
    @Test func aLockedTextStaysAsItIs() throws {
        let preset = PresetLibrary.all()[0], engine = BookEngine()
        var book = EditMutationsTests.fixtureBook()
        let pageID = EditMutationsTests.page1ID, id = UUID()
        EditMutations.addTextSlot(in: &book, pageID: pageID, id: id)
        let layout = try #require(engine.textLayouts(for: pageID, in: book, preset: preset).first)
        #expect(book.pages[1].textSlots.last?.isUserLocked == nil)   // new text can be edited at once
        EditMutations.toggleTextSlotLock(in: &book, slotID: id)
        #expect(book.pages[1].textSlots.last?.isUserLocked == true)

        let locked = book
        let other = StyledText(string: "Other", pointSizeFactor: 0.05)
        EditMutations.setText(in: &book, slotID: id, text: other)
        EditMutations.setTextFrame(in: &book, slotID: id, frame: .full)
        EditMutations.setTextRole(in: &book, slotID: id, .title)
        EditMutations.toggleTextFrame(in: &book, slotID: id)
        EditMutations.removeTextSlot(in: &book, slotID: id)
        #expect(book == locked)
        EditMutations.applyAlternative(in: &book, candidate: layout, pageID: pageID, pageSize: preset.trimSize)
        #expect(book.pages[1].textSlots == locked.pages[1].textSlots)

        EditMutations.toggleTextSlotLock(in: &book, slotID: id)
        #expect(book.pages[1].textSlots.last?.isUserLocked == nil)
        #expect(book.pages[1].textSlots.last?.isLocked == true)      // a rebuild still leaves it alone
        EditMutations.setText(in: &book, slotID: id, text: other)
        #expect(book.pages[1].textSlots.last?.text.string == "Other")
    }

    @Test func shuffleAndNewPlacesLeaveALockedTextWhereItIs() throws {
        let preset = PresetLibrary.all()[0], engine = BookEngine(), pageID = EditMutationsTests.page1ID
        var book = EditMutationsTests.fixtureBook()
        EditMutations.applyAlternative(in: &book, candidate: try #require(engine.textLayouts(for: pageID, in: book, preset: preset).first),
                                       pageID: pageID, pageSize: preset.trimSize)
        #expect(book.pages[1].canShuffleLayout)
        EditMutations.toggleTextSlotLock(in: &book, slotID: book.pages[1].textSlots[0].id)
        #expect(!book.pages[1].canShuffleLayout)
        let locked = book
        EditMutations.shuffleLayout(in: &book, pageID: pageID, engine: engine, preset: preset)
        #expect(book == locked)
        EditMutations.addPhotoPlace(in: &book, pageID: pageID, slotID: UUID(), withText: true, engine: engine, preset: preset)
        #expect(book.pages[1].photoSlots.count == locked.pages[1].photoSlots.count + 1)
        #expect(Array(book.pages[1].textSlots.prefix(locked.pages[1].textSlots.count)) == locked.pages[1].textSlots)
    }

    @Test func removeTextSlotDeletesIt() {
        var book = EditMutationsTests.fixtureBook()
        #expect(EditMutations.locateTextSlot(EditMutationsTests.page2TextID, in: book) != nil)
        EditMutations.removeTextSlot(in: &book, slotID: EditMutationsTests.page2TextID)
        #expect(EditMutations.locateTextSlot(EditMutationsTests.page2TextID, in: book) == nil)
    }

    @Test func removeTextSlotNoOpForUnknownSlot() {
        var book = EditMutationsTests.fixtureBook()
        let copy = book
        EditMutations.removeTextSlot(in: &book, slotID: UUID())
        #expect(book == copy)
    }
}
