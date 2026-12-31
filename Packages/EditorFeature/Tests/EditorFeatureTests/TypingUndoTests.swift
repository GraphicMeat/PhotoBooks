#if os(macOS)
import AppKit
import PhotoBookCore
import SwiftUI
import Testing
@testable import EditorFeature

/// Undo while typing takes back the last words, not all of them.
@MainActor struct TypingUndoTests {
    private final class Typed: ObservableObject {
        @Published var text = StyledText(string: "", fontName: "Baskerville", pointSizeFactor: 0.03)
    }

    private struct Page: View {
        @ObservedObject var typed: Typed
        var body: some View {
            let slot = TextSlot(frame: NormRect(x: 0, y: 0, width: 1, height: 1), text: typed.text)
            RichTextView(slot: slot, style: .standard, renderHeight: 600, selection: 0..<0,
                         onInsert: { typed.text.replace($1, with: $0) }, onSelect: { _ in },
                         onToggleBold: {}, onToggleItalic: {}, onToggleUnderline: {})
        }
    }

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

    @Test func undoTakesBackWhatWasTypedSinceTheCursorMoved() throws {
        let typed = Typed()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Page(typed: typed))
        turn()
        let view = try #require(window.contentView.flatMap { find(in: $0) })
        window.makeFirstResponder(view)
        type("Dear all", in: view)
        view.moveLeft(nil); turn()
        view.moveRight(nil); turn()
        type(" oops", in: view)
        #expect(typed.text.string == "Dear all oops")
        view.undoManager?.undo()
        turn()
        #expect(view.string == "Dear all")
        #expect(typed.text.string == "Dear all")
        view.undoManager?.redo()
        turn()
        #expect(view.string == "Dear all oops")
    }
}
#endif
