import CoreGraphics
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
}
