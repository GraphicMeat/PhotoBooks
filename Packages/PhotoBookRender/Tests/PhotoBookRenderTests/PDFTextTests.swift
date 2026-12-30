import CoreText
import Foundation
import PhotoBookCore
import Testing
@testable import PhotoBookRender

@Suite struct PDFTextTests {

    @Test func fontResolutionAndSize() {
        // "" defers to the style default; size = factor × renderHeight.
        let styled = StyledText(string: "Hi", fontName: "", pointSizeFactor: 0.05,
                                colorHex: "#000000", alignment: .center)
        let attributed = PDFText.attributedString(for: styled, style: .standard,
                                                  renderHeight: 504)
        let font = attributed.attribute(NSAttributedString.Key(kCTFontAttributeName as String),
                                        at: 0, effectiveRange: nil)
        let ctFont = font as! CTFont
        #expect(abs(CTFontGetSize(ctFont) - 25.2) < 1e-9)        // 0.05 × 504
        #expect(CTFontCopyPostScriptName(ctFont) as String == "HelveticaNeue")

        // Unknown PostScript names substitute (never nil) at the same size.
        let unknown = StyledText(string: "Hi", fontName: "NoSuchFont-Bold",
                                 pointSizeFactor: 0.05, colorHex: "#000000",
                                 alignment: .center)
        let attributed2 = PDFText.attributedString(for: unknown, style: .standard,
                                                   renderHeight: 504)
        let ctFont2 = attributed2.attribute(NSAttributedString.Key(kCTFontAttributeName as String),
                                            at: 0, effectiveRange: nil) as! CTFont
        #expect(abs(CTFontGetSize(ctFont2) - 25.2) < 1e-9)
    }

    /// Line height counts in ems, whatever the font's own spacing is.
    @Test(arguments: ["Baskerville", "HelveticaNeue", "Georgia"]) func lineHeightSetsTheDistanceBetweenLines(font: String) {
        func height(lines: Int) -> Double {
            let text = StyledText(string: Array(repeating: "Hamburg", count: lines).joined(separator: "\n"),
                                  fontName: font, pointSizeFactor: 12 / 576)
            return PDFText.suggestedHeight(
                of: PDFText.attributedString(for: text, style: .standard, renderHeight: 576, lineHeight: 1.4),
                constrainedToWidth: 300)
        }
        #expect(abs((height(lines: 21) - height(lines: 1)) / 20 - 1.4 * 12) < 0.6)
    }

    @Test func emptyLineBetweenParagraphsIsHalfAsHigh() {
        func height(_ string: String, lineHeight: Double?) -> Double {
            PDFText.suggestedHeight(
                of: PDFText.attributedString(for: StyledText(string: string, fontName: "Baskerville", pointSizeFactor: 12 / 576),
                                             style: .standard, renderHeight: 576, lineHeight: lineHeight),
                constrainedToWidth: 300)
        }
        let line = 12 * 1.4, extra = height("One\n\nTwo", lineHeight: 1.4) - height("One\nTwo", lineHeight: 1.4)
        #expect(extra > 0.4 * line && extra < 0.75 * line)
        // Captions stay as typed.
        let caption = height("One\n\nTwo", lineHeight: nil) - height("One\nTwo", lineHeight: nil)
        #expect(caption > 12)
    }
}
