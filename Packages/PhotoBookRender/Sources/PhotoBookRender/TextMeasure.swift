import CoreGraphics
import CoreText
import Foundation
import PhotoBookCore

/// Measures text exactly as the PDF draws it, for layouts that follow the
/// length of the text (`TextHeight`).
public enum TextMeasure {
    /// The share of the page's height `slot`'s text needs, set `width` (a
    /// share of the page's width) wide.
    public static func height(of slot: TextSlot, width: Double, trimSize: SizeInches, style: BookStyle) -> Double {
        let pageHeight = trimSize.height * PDFExporter.pointsPerInch
        let attributed = PDFText.attributedString(for: slot.text, style: style, renderHeight: pageHeight,
                                                  lineHeight: slot.lineHeight)
        return PDFText.suggestedHeight(
            of: attributed, constrainedToWidth: width * trimSize.width * PDFExporter.pointsPerInch) / pageHeight
    }

    /// How many UTF-16 units of the slot's text its box holds, in whole lines.
    public static func fittingLength(of slot: TextSlot, trimSize: SizeInches, style: BookStyle) -> Int {
        let page = CGSize(width: trimSize.width * PDFExporter.pointsPerInch, height: trimSize.height * PDFExporter.pointsPerInch)
        let box = PDFText.textRect(of: slot, in: SlotGeometry.rect(for: slot.frame, in: page), renderHeight: page.height)
        let attributed = PDFText.attributedString(for: slot.text, style: style, renderHeight: page.height,
                                                  lineHeight: slot.lineHeight)
        var fits = CFRange()
        CTFramesetterSuggestFrameSizeWithConstraints(
            CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0), nil, box.size, &fits)
        // Spaces and empty lines at the end need no room.
        let text = slot.text.string as NSString
        let rest = text.substring(from: min(fits.length, text.length))
        return rest.allSatisfy(\.isWhitespace) ? text.length : fits.length
    }
}
