#if os(macOS)
import AppKit
import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookImport
import SwiftUI
import Testing
@testable import EditorFeature

/// The text view on the page and the model's undo, together.
@MainActor struct TypingUndoTests {
    private func find(in view: NSView) -> TypingTextView? {
        (view as? TypingTextView) ?? view.subviews.lazy.compactMap { find(in: $0) }.first
    }

    private func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    private func type(_ words: String, in view: NSTextView) {
        for letter in words {
            view.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
            turn()
        }
    }

    @Test func undoTakesBackLooksAndWordsInTurn() throws {
        var book = Book(title: "", presetID: PresetLibrary.all()[0].id, style: .standard)
        let slot = TextSlot(frame: .full, text: StyledText(string: "", fontName: "Baskerville", pointSizeFactor: 0.03))
        book.pages = [Page(origin: .template(id: "blank"), textSlots: [slot])]
        let editor = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
        editor.beginTextEditing(slot.id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PageTextEditor(editor: editor, style: .standard, slot: slot,
                                                                    size: CGSize(width: 400, height: 400), renderHeight: 400))
        turn()
        let view = try #require(window.contentView.flatMap { find(in: $0) })
        window.makeFirstResponder(view)
        type("Dear all", in: view)
        view.selectAll(nil); turn()
        view.toggleBold(); turn()
        #expect(editor.typing?.text.format?.isBold == true)
        // As the Edit menu does it: the first in the chain that knows how.
        func send(_ action: String) {
            let item = NSMenuItem(title: "", action: Selector((action)), keyEquivalent: "")
            #expect(window.firstResponder === view && view.validateMenuItem(item))
            view.doCommand(by: item.action!); turn()
        }
        send("undo:")
        #expect(view.string == "Dear all" && editor.typing?.text.format?.isBold == nil)
        send("undo:")
        #expect(view.string == "" && editor.typing?.text.string == "")
        send("redo:")
        #expect(view.string == "Dear all")
        editor.endTextEditing()
    }
}
#endif
