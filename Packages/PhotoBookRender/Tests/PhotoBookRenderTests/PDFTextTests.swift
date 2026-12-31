import CoreText
import Foundation
import PhotoBookCore
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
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

    // MARK: Looks of single words, lists, drop cap

    private func attributed(_ text: StyledText, lineHeight: Double? = 1.4) -> NSAttributedString {
        PDFText.attributedString(for: text, style: .standard, renderHeight: 576, lineHeight: lineHeight)
    }

    private func fontName(_ text: StyledText, at index: Int) -> String {
        CTFontCopyPostScriptName(attributed(text).attribute(PDFText.fontKey, at: index, effectiveRange: nil) as! CTFont) as String
    }

    @Test func boldAndItalicTakeTheFacesOfTheFamily() {
        var text = StyledText(string: "One two", fontName: "Baskerville", pointSizeFactor: 12 / 576)
        text.set(\.isBold, true, in: 4..<7)
        #expect(fontName(text, at: 0) == "Baskerville" && fontName(text, at: 5) == "Baskerville-Bold")
        text.set(\.isItalic, true)
        #expect(fontName(text, at: 0) == "Baskerville-Italic" && fontName(text, at: 5) == "Baskerville-BoldItalic")
        // Off takes the bold out of a bold font.
        text = StyledText(string: "One", fontName: "Baskerville-Bold", pointSizeFactor: 12 / 576)
        text.set(\.isBold, false)
        #expect(fontName(text, at: 0) == "Baskerville")
    }

    @Test func spacingAndIndentsTakeRoom() {
        let plain = StyledText(string: "Hamburg\nHamburg\nHamburg", fontName: "Baskerville", pointSizeFactor: 12 / 576)
        func height(_ change: (inout StyledText) -> Void) -> Double {
            var text = plain
            change(&text)
            return PDFText.suggestedHeight(of: attributed(text), constrainedToWidth: 60)
        }
        let before = height { _ in }
        #expect(abs(height { $0.set(\.lineSpacing, 2) } - before - 2 * 12 * 1.4) < 1.5)
        #expect(abs(height { $0.set(\.spaceAfter, 10 / 576) } - before - 20) < 11)
        // Set in so far that a word no longer fits its line.
        #expect(height { $0.set(\.indent, 30 / 576) } > before + 12)
    }

    /// Dark pixels of `text` drawn into a 200 x 100 box, by what `inside` picks.
    private func ink(_ text: StyledText, topAligned: Bool = true, where inside: (Int, Int) -> Bool) -> Int {
        let width = 200, height = 100
        var pixels = [UInt8](repeating: 255, count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.translateBy(x: 0, y: Double(height))
            context.scaleBy(x: 1, y: -1)
            PDFText.draw(text, style: .standard, slotRect: CGRect(x: 0, y: 0, width: width, height: height), renderHeight: 576,
                         topAligned: topAligned, lineHeight: 1.4, in: context)
        }
        return pixels.indices.count { pixels[$0] < 128 && inside($0 % width, $0 / width) }
    }

    @Test func listsHaveSignsLeftOfTheText() {
        var text = StyledText(string: "Hamburg\nHamburg", fontName: "Baskerville", pointSizeFactor: 12 / 576)
        text.set(\.indent, 20 / 576)
        #expect(ink(text) { x, _ in x < 20 } == 0)
        let without = ink(text) { _, _ in true }
        text.set(\.list, .number)
        #expect(ink(text) { x, _ in x < 20 } == 0)
        #expect(ink(text) { x, _ in (20..<40).contains(x) } > 5)
        #expect(ink(text) { _, _ in true } > without)
    }

    @Test func aLineGoesThroughStruckLetters() {
        var text = StyledText(string: "nnnn", fontName: "Baskerville", pointSizeFactor: 24 / 576)
        let plain = ink(text) { _, _ in true }
        text.set(\.isStruckThrough, true, in: 0..<4)
        #expect(ink(text) { _, _ in true } > plain + 10)
    }

    @Test func aDropCapIsThreeLinesHighAndTheTextGoesAround() {
        var text = StyledText(string: "Hamburg " + Array(repeating: "ne", count: 60).joined(separator: " "),
                              fontName: "Baskerville", pointSizeFactor: 12 / 576)
        let plain = PDFText.suggestedHeight(of: attributed(text), constrainedToWidth: 200)
        text.hasDropCap = true
        // The H fills the left corner down to the third line.
        #expect(ink(text) { x, y in x < 12 && (20..<40).contains(y) } > 20)
        let height = PDFText.suggestedHeight(of: attributed(text), constrainedToWidth: 200)
        #expect(height >= plain - 2 && height < plain + 3 * 12 * 1.4)
        // A box as high as that holds all of it.
        #expect(PDFText.fittingLength(of: attributed(text), in: CGSize(width: 200, height: height)) == text.string.utf16.count)
        #expect(PDFText.fittingLength(of: attributed(text), in: CGSize(width: 200, height: height - 20)) < text.string.utf16.count)
        // The same in a box of numbers whose first paragraph is no list.
        var mixed = text
        mixed.string += "\nne"
        mixed.set(\.list, .number)
        mixed.set(\.list, TextList.none, in: 0..<1)
        #expect(ink(mixed) { x, y in x < 12 && y < 40 } == ink(text) { x, y in x < 12 && y < 40 })
        // Numbers right below the first line stand beside the letter, not on it.
        var beside = StyledText(string: "H\nne\nne", fontName: "Baskerville", pointSizeFactor: 12 / 576)
        beside.hasDropCap = true
        beside.set(\.list, .number, in: 2..<7)
        var alone = beside
        alone.string = "H"
        let edge = (0..<200).last { column in ink(alone) { x, _ in x == column } > 0 }!
        #expect(ink(beside) { x, _ in x <= edge } == ink(alone) { x, _ in x <= edge })
        // One letter alone still needs its three lines.
        text.string = "H"
        #expect(PDFText.suggestedHeight(of: attributed(text), constrainedToWidth: 200) > 2 * 12 * 1.4)
    }

    @Test func theTextViewGetsTheSameFontsAndTheSigns() {
        var slot = TextSlot(frame: .full, text: StyledText(string: "One\nTwo", fontName: "Baskerville", pointSizeFactor: 12 / 576),
                            isTopAligned: true)
        slot.text.set(\.list, .bullet)
        let (text, markers) = TextTyping.content(of: slot, style: .standard, renderHeight: 576)
        #expect(text.string == "One\nTwo" && markers.map(\.location) == [0, 4] && markers[0].sign.string == "•")
        let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(abs((style?.headIndent ?? 0) - markers[0].gap) < 0.01 && markers[0].gap > 5)
    }
}
