#if os(macOS)
import AppKit
import CoreText
import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookImport
import SwiftUI
import Testing
@testable import EditorFeature
@testable import PhotoBookRender

/// Text stands still when typing ends: a small page has its lines where they print.
@MainActor struct TypingLayoutTests {
    private let pageSide = 170.0

    private func find(in view: NSView) -> TypingTextView? {
        (view as? TypingTextView) ?? view.subviews.lazy.compactMap { find(in: $0) }.first
    }

    /// A text of ten lines being typed on a small page, and what a print point is on it.
    private func typing(_ font: String, isTopAligned: Bool, hasEmptyLines: Bool = false, pageSide: Double = 170) throws -> (window: NSWindow, view: TypingTextView, slot: TextSlot, print: Double, editor: BookEditorModel) {
        let preset = PresetLibrary.all()[0], print = preset.trimSize.height * 72
        var book = Book(title: "", presetID: preset.id, style: .standard)
        let slot = TextSlot(frame: .full, text: StyledText(string: (0..<10).map { hasEmptyLines && $0 % 3 == 2 ? "" : "Line \($0) of ten" }.joined(separator: "\n"),
                                                           fontName: font, pointSizeFactor: 12 / print), isTopAligned: isTopAligned)
        book.pages = [Page(origin: .template(id: "blank"), textSlots: [slot])]
        let editor = BookEditorModel(document: BookDocument(book: book), photoKitProvider: PhotoKitProvider())
        editor.beginTextEditing(slot.id)
        let size = CGSize(width: pageSide, height: pageSide)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PageTextEditor(editor: editor, style: .standard, slot: slot, size: size, renderHeight: pageSide)
            .frame(width: pageSide, height: pageSide, alignment: .topLeading))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return (window, try #require(window.contentView.flatMap { find(in: $0) }), slot, print, editor)
    }

    @Test(arguments: ["Baskerville", "HelveticaNeue", "Georgia", "Palatino"], [(true, false), (true, true), (false, false), (false, true)])
    func linesStandWhereTheyPrint(font: String, kind: (isTopAligned: Bool, hasEmptyLines: Bool)) throws {
        let isTopAligned = kind.isTopAligned
        let (_, view, slot, print, editor) = try typing(font, isTopAligned: isTopAligned, hasEmptyLines: kind.hasEmptyLines)
        let layout = try #require(view.layoutManager), text = slot.text.string as NSString
        layout.ensureLayout(for: try #require(view.textContainer))
        var typed: [Double] = []
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { _, range, _, _ in
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let y = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + layout.location(forGlyphAt: glyph).y
            typed.append(view.convert(NSPoint(x: 0, y: y), to: nil).y * print / pageSide)
        }
        let drawn = PDFText.attributedString(for: slot.text, style: .standard, renderHeight: print, lineHeight: slot.lineHeight)
        let height = PDFText.suggestedHeight(of: drawn, constrainedToWidth: print)
        let font = drawn.attribute(PDFText.fontKey, at: 0, effectiveRange: nil) as! CTFont
        // As `PDFText.draw` puts it on the page.
        let top = isTopAligned ? CTFontGetCapHeight(font) - CTFontGetAscent(font) : (print - height) / 2
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(drawn), CFRange(),
                                             CGPath(rect: CGRect(x: 0, y: 0, width: print, height: height), transform: nil), nil)
        var printed = [CGPoint](repeating: .zero, count: typed.count)
        CTFrameGetLineOrigins(frame, CFRange(), &printed)
        #expect(typed.count == 10)
        // The view itself stands on whole pixels.
        #expect(abs((print - typed[0]) - (top + height - printed[0].y)) < print / pageSide)
        // An empty line has no place of its own in a text view.
        for line in typed.indices where !(kind.hasEmptyLines && line % 3 == 2) {
            #expect(abs((typed[0] - typed[line]) - (printed[0].y - printed[line].y)) < 0.5, "line \(line)")
        }
        editor.endTextEditing()
    }

    @Test func aClickPutsTheCursorAtItsLetter() throws {
        let (window, view, slot, _, editor) = try typing("Georgia", isTopAligned: true)
        let layout = try #require(view.layoutManager), container = try #require(view.textContainer)
        let letter = (slot.text.string as NSString).range(of: "6 of").location
        let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: letter, length: 1), actualCharacterRange: nil), in: container)
        let point = view.convert(NSPoint(x: box.minX + 0.1 * box.width, y: box.midY), to: nil)
        let content = try #require(window.contentView)
        #expect(content.hitTest(content.superview!.convert(point, from: nil)) === view)
        #expect(view.characterIndexForInsertion(at: view.convert(point, from: nil)) == letter)
        editor.endTextEditing()
    }

    /// A page has no size for a moment while the iPad's keyboard comes or goes.
    @Test func aPageWithoutSizeIsNoTrouble() throws {
        let (_, view, _, _, editor) = try typing("Georgia", isTopAligned: true, pageSide: 0)
        #expect(view.frame.width.isFinite && view.frame.height.isFinite)
        editor.endTextEditing()
    }
}
#endif
