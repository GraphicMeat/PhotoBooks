import CoreText
import Foundation
import PhotoBookCore
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What a text view needs to show a slot's text while it is typed, as it will
/// be printed. The large first letter shows once typing ends.
public enum TextTyping {
    #if canImport(AppKit)
    public typealias PlatformColor = NSColor
    #else
    public typealias PlatformColor = UIColor
    #endif

    public struct Marker {
        /// Where the paragraph starts, and how far left of it the sign stands.
        public var location: Int
        public var gap: Double
        public var sign: NSAttributedString
    }

    /// The text with the attributes text views know, and the signs of lists,
    /// which are not part of the string.
    public static func content(of slot: TextSlot, style: BookStyle, renderHeight: Double) -> (text: NSAttributedString, markers: [Marker]) {
        var text = slot.text
        text.hasDropCap = nil
        let drawn = PDFText.attributedString(for: text, style: style, renderHeight: renderHeight, lineHeight: slot.lineHeight)
        var markers: [Marker] = []
        drawn.enumerateAttribute(PDFText.markerKey, in: NSRange(location: 0, length: drawn.length)) { value, range, _ in
            guard let marker = value as? PDFText.Marker else { return }
            markers.append(Marker(location: range.location, gap: marker.gap, sign: forTextView(marker.sign)))
        }
        return (forTextView(drawn), markers)
    }

    private static func forTextView(_ drawn: NSAttributedString) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: drawn), all = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: all) { attributes, range, _ in
            var attributes = attributes
            attributes[PDFText.markerKey] = nil
            if let color = attributes.removeValue(forKey: PDFText.colorKey) {
                attributes[.foregroundColor] = PlatformColor(cgColor: color as! CGColor)
            }
            if let paragraph = attributes[PDFText.paragraphKey] {
                attributes[.paragraphStyle] = paragraphStyle(paragraph as! CTParagraphStyle)
            }
            text.setAttributes(attributes, range: range)
        }
        return text
    }

    private static func paragraphStyle(_ drawn: CTParagraphStyle) -> NSMutableParagraphStyle {
        func length(_ spec: CTParagraphStyleSpecifier) -> CGFloat {
            var value: CGFloat = 0
            CTParagraphStyleGetValueForSpecifier(drawn, spec, MemoryLayout<CGFloat>.size, &value)
            return value
        }
        var alignment = CTTextAlignment.natural
        CTParagraphStyleGetValueForSpecifier(drawn, .alignment, MemoryLayout<CTTextAlignment>.size, &alignment)
        let style = NSMutableParagraphStyle()
        style.alignment = switch alignment {
        case .center: .center
        case .right: .right
        case .justified: .justified
        default: .natural
        }
        style.lineSpacing = length(.lineSpacingAdjustment)
        style.paragraphSpacingBefore = length(.paragraphSpacingBefore)
        style.paragraphSpacing = length(.paragraphSpacing)
        style.firstLineHeadIndent = length(.firstLineHeadIndent)
        style.headIndent = length(.headIndent)
        return style
    }

    /// Where the text view stands in a box of `size`, so its lines are where
    /// they print. It reaches over the end of the box when the text does.
    public static func frame(of slot: TextSlot, in size: CGSize, style: BookStyle, renderHeight: Double) -> CGRect {
        let box = PDFText.textRect(of: slot, in: CGRect(origin: .zero, size: size), renderHeight: renderHeight)
        var text = slot.text
        text.hasDropCap = nil
        // An empty line at the end counts too, or the cursor would leave the view.
        if text.string.isEmpty || text.string.hasSuffix("\n") { text.string += "x" }
        let attributed = PDFText.attributedString(for: text, style: style, renderHeight: renderHeight, lineHeight: slot.lineHeight)
        let font = attributed.attribute(PDFText.fontKey, at: 0, effectiveRange: nil) as! CTFont
        let height = PDFText.suggestedHeight(of: attributed, constrainedToWidth: box.width)
        let y = slot.isTopAligned == true ? box.minY - (CTFontGetAscent(font) - CTFontGetCapHeight(font))
            : box.minY + max(0, box.height - height - (text.isRuled == true ? 0.4 * text.pointSizeFactor * renderHeight : 0)) / 2
        // Room for a line more, for when the text view breaks one differently.
        return CGRect(x: box.minX, y: y, width: box.width, height: height + 2 * CTFontGetSize(font))
    }

    /// How far a line in `font` reaches above and below where its letters
    /// stand, in print. Core Text rounds this, and gives some fonts, such as
    /// Palatino, more than they ask for; text views do neither.
    public static func lineExtent(of font: CTFont) -> (above: Double, below: Double) {
        let height = 100_000.0
        let sample = CTFramesetterCreateWithAttributedString(NSAttributedString(string: "x\nx", attributes: [PDFText.fontKey: font]))
        let frame = CTFramesetterCreateFrame(sample, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: height, height: height), transform: nil), nil)
        var origins = [CGPoint](repeating: .zero, count: 2)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 2), &origins)
        let above = height - origins[0].y
        return (above, origins[0].y - origins[1].y - above)
    }

    /// The font a look comes to, for the menus that show it.
    public static func font(of format: TextFormat, style: BookStyle) -> (name: String, isBold: Bool, isItalic: Bool, hasBold: Bool, hasItalic: Bool) {
        let font = PDFText.font(format, style: style, size: 12), traits = CTFontGetSymbolicTraits(font)
        func has(_ trait: CTFontSymbolicTraits) -> Bool {
            traits.contains(trait) || CTFontCreateCopyWithSymbolicTraits(font, 0, nil, trait, trait) != nil
        }
        return (CTFontCopyPostScriptName(font) as String, traits.contains(.traitBold), traits.contains(.traitItalic),
                has(.traitBold), has(.traitItalic))
    }
}
