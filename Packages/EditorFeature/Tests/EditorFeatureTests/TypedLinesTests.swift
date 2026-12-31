import CoreText
import PhotoBookCore
import Testing
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@testable import EditorFeature
@testable import PhotoBookRender

/// Each line of a text view stands where Core Text prints it, on the Mac and
/// on the iPad, whose text views measure fonts differently.
@MainActor struct TypedLinesTests {
    /// Line by line, from the top of the text down to the letters.
    private func baselines(_ slot: TextSlot) -> (typed: [Double], printed: [Double]) {
        let drawn = PDFText.attributedString(for: slot.text, style: .standard, renderHeight: 576, lineHeight: slot.lineHeight)
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(drawn), CFRange(),
                                             CGPath(rect: CGRect(x: 0, y: 0, width: 300, height: 5000), transform: nil), nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)

        let storage = NSTextStorage(), layout = MarkerLayoutManager(), container = NSTextContainer(size: CGSize(width: 300, height: 1e6))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        storage.setAttributedString(TextTyping.content(of: slot, style: .standard, renderHeight: 576).text)
        layout.ensureLayout(for: container)

        var typed: [Double] = [], printed: [Double] = []
        for (line, origin) in zip(lines, origins) {
            let start = CTLineGetStringRange(line).location
            // A line break by itself has no place of its own in a text view.
            guard (slot.text.string as NSString).character(at: start) != 10 else { continue }
            let glyph = layout.glyphIndexForCharacter(at: start)
            var range = NSRange()
            let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            #expect(range.location == glyph, "the line breaks where it prints")
            typed.append(rect.minY + layout.location(forGlyphAt: glyph).y)
            printed.append(5000 - origin.y)
        }
        return (typed, printed)
    }

    private static let paragraph = "The forest ends quite suddenly. One moment you are walking in the shade, on a soft path full of roots."

    @Test(arguments: ["Palatino-Roman", "Helvetica", "HoeflerText-Regular", "Georgia", "Baskerville", "HelveticaNeue", "HiraMinProN-W3", "Rockwell-Regular"],
          [true, false])
    func linesStandWhereTheyPrint(font: String, isBookText: Bool) {
        for points in [8.5, 11, 25] {
            let slot = TextSlot(frame: .full, text: StyledText(string: [Self.paragraph, Self.paragraph, Self.paragraph].joined(separator: "\n\n"),
                                                               fontName: font, pointSizeFactor: points / 576), isTopAligned: isBookText)
            let (typed, printed) = baselines(slot)
            #expect(typed.count > 3)
            #expect(zip(typed, printed).allSatisfy { abs($0 - $1) < 0.1 }, "\(font) \(points): typed \(typed), printed \(printed)")
        }
    }

    @Test(arguments: ["Palatino-Roman", "Georgia"]) func looksOfTheirOwnKeepTheirLines(font: String) {
        var text = StyledText(string: [Self.paragraph, Self.paragraph, Self.paragraph].joined(separator: "\n"),
                              fontName: font, pointSizeFactor: 11.0 / 576)
        var spaced = TextFormat(), large = TextFormat()
        (spaced.lineSpacing, spaced.spaceBefore, spaced.spaceAfter) = (1.5, 0.02, 0.01)
        (large.sizeScale, large.fontName) = (1.8, "Helvetica")
        text.format = spaced
        // One large word, in the middle of the second paragraph.
        text.spans = [TextSpan(Self.paragraph.utf16.count + 40..<Self.paragraph.utf16.count + 50, large)]
        let (typed, printed) = baselines(TextSlot(frame: .full, text: text, isTopAligned: true))
        #expect(zip(typed, printed).allSatisfy { abs($0 - $1) < 0.1 }, "typed \(typed), printed \(printed)")
    }
}
