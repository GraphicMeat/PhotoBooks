import CoreGraphics
import CoreText
import Foundation
import PhotoBookCore

/// Shared Core Text plumbing for the PDF half: ONE attributed-string
/// builder used by both `Preflight.textOverflows` and `PDFPageRenderer`,
/// so the overflow check measures exactly what export draws (D5).
enum PDFText {

    /// `StyledText` → Core Text attributed string at a concrete render
    /// height. Font: PostScript name; `""` falls back to the style's
    /// default font; an unresolvable name falls back via CTFont's
    /// substitution (CTFontCreateWithName never fails). Size:
    /// `pointSizeFactor × renderHeight` via `SlotGeometry.fontPoints` —
    /// `renderHeight` is the page's render height in points (trim height
    /// × 72 for print), the same convention the screen renderer uses.
    /// `lineHeight` is in ems (`TextSlot.lineHeight`); nil = the font's own.
    static func attributedString(for text: StyledText, style: BookStyle, renderHeight: Double,
                                 lineHeight: Double? = nil) -> NSAttributedString {
        let size = SlotGeometry.fontPoints(factor: text.pointSizeFactor,
                                           renderHeight: renderHeight)
        let name = text.fontName.isEmpty ? style.defaultFontName : text.fontName
        let font = CTFontCreateWithName(name as CFString, size, nil)

        let c = ColorHex.components(text.colorHex)
        let color = CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)

        var alignment: CTTextAlignment = switch text.alignment {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        case .justified: .justified
        }
        // Added between lines, so the first one stays at the top of the box.
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        var spacing = lineHeight.map { max(0, CGFloat($0 * size) - natural) } ?? 0
        let paragraphStyle = withUnsafeBytes(of: &alignment) { alignment in
            withUnsafeBytes(of: &spacing) { spacing in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .alignment, valueSize: alignment.count,
                                            value: alignment.baseAddress!),
                    CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: spacing.count,
                                            value: spacing.baseAddress!),
                ], 2)
            }
        }

        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let attributed = NSMutableAttributedString(string: text.string, attributes: [
            fontKey: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
        ])
        let kernKey = NSAttributedString.Key(kCTKernAttributeName as String), all = NSRange(location: 0, length: attributed.length)
        if let tracking = text.tracking { attributed.addAttribute(kernKey, value: tracking * size, range: all) }
        let lead = text.hasLeadIn == true ? leadIn(of: text.string) : 0
        if lead > 0 {
            let title = style.textStyles?[TextRole.title.rawValue]?.fontName ?? TextRole.fontName
            let leadFont = CTFontCreateWithName((title.isEmpty ? style.defaultFontName : title) as CFString, size * 0.85, nil)
            attributed.addAttributes([fontKey: leadFont, kernKey: 0.12 * size], range: NSRange(location: 0, length: lead))
        }
        // In book text an empty line between paragraphs is half as high.
        if lineHeight != nil {
            let half = CTFontCreateWithName(name as CFString, size * 0.4, nil)
            let characters = text.string as NSString
            for i in 1..<max(1, characters.length) where characters.character(at: i) == 10
                && characters.character(at: i - 1) == 10 {
                attributed.addAttribute(fontKey, value: half, range: NSRange(location: i, length: 1))
            }
        }
        return attributed
    }

    /// UTF-16 length of the words in capitals a text starts with; 0 for a
    /// single letter, which starts many sentences.
    static func leadIn(of string: String) -> Int {
        var end = string.startIndex
        var letters = 0
        for word in string.split(whereSeparator: \.isWhitespace) {
            let cased = word.filter(\.isLetter)
            guard cased.allSatisfy(\.isUppercase), !(cased.isEmpty && letters == 0) else { break }
            letters += cased.count
            if !cased.isEmpty { end = word.endIndex }
        }
        return letters > 1 ? string[..<end].utf16.count : 0
    }

    /// A row of round dots, as wide apart as in a table of contents.
    private static func dots(from start: CGPoint, to x: Double, size: Double, colorHex: String, in context: CGContext) {
        guard x > start.x else { return }
        let c = ColorHex.components(colorHex), dot = max(0.8, size * 0.07)
        context.saveGState()
        context.setStrokeColor(CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
        context.setLineWidth(dot)
        context.setLineCap(.round)
        context.setLineDash(phase: 0, lengths: [0, dot * 3])
        context.move(to: start)
        context.addLine(to: CGPoint(x: x, y: start.y))
        context.strokePath()
        context.restoreGState()
    }

    /// The footer: what stands before the tab on the left, the rest on the
    /// right, and between them the dotted line, if the user wants one.
    private static func drawFooter(_ slot: TextSlot, style: BookStyle, slotRect: CGRect, renderHeight: Double,
                                   in context: CGContext) {
        let parts = slot.text.string.components(separatedBy: "\t")
        var ends = [slotRect.minX, slotRect.maxX]
        for (index, part) in parts.prefix(2).enumerated() where !part.isEmpty {
            var text = slot.text
            text.string = part
            text.alignment = index == 0 ? .leading : .trailing
            text.isRuled = nil
            let line = CTLineCreateWithAttributedString(attributedString(for: text, style: style, renderHeight: renderHeight))
            let width = min(CTLineGetTypographicBounds(line, nil, nil, nil), slotRect.width)
            draw(text, style: style, slotRect: slotRect, renderHeight: renderHeight, in: context)
            let gap = 0.6 * slot.text.pointSizeFactor * renderHeight
            ends[index] += index == 0 ? width + gap : -width - gap
        }
        guard slot.text.isRuled == true else { return }
        let size = slot.text.pointSizeFactor * renderHeight
        dots(from: CGPoint(x: ends[0], y: slotRect.midY), to: ends[1], size: size, colorHex: slot.text.colorHex, in: context)
    }

    /// Space between a framed box's edge and its text, and the frame's width,
    /// as shares of the page height.
    static let framePadding = 0.03, frameWidth = 0.006

    /// The part of `rect` that holds the slot's text.
    static func textRect(of slot: TextSlot, in rect: CGRect, renderHeight: Double) -> CGRect {
        guard slot.isBoxed == true else { return rect }
        let padding = min(framePadding * renderHeight, rect.width / 4, rect.height / 4)
        return rect.insetBy(dx: padding, dy: padding)
    }

    /// Draws a slot as printed: its white framed box, if any, then its text.
    static func draw(_ slot: TextSlot, style: BookStyle, slotRect: CGRect, renderHeight: Double,
                     in context: CGContext) {
        if slot.isBoxed == true {
            let line = frameWidth * renderHeight
            context.saveGState()
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(slotRect)
            context.setStrokeColor(CGColor(srgbRed: 0.13, green: 0.13, blue: 0.13, alpha: 1))
            context.stroke(slotRect.insetBy(dx: line / 2, dy: line / 2), width: line)
            context.restoreGState()
        }
        if slot.role == .footer, slot.text.string.contains("\t") {
            return drawFooter(slot, style: style, slotRect: slotRect, renderHeight: renderHeight, in: context)
        }
        draw(slot.text, style: style, slotRect: textRect(of: slot, in: slotRect, renderHeight: renderHeight),
             renderHeight: renderHeight, topAligned: slot.isTopAligned == true, lineHeight: slot.lineHeight, in: context)
    }

    /// Height Core Text needs to lay the whole string out at `width`.
    static func suggestedHeight(of attributed: NSAttributedString,
                                constrainedToWidth width: Double) -> Double {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil)
        return size.height
    }

    /// Draws `text` into `slotRect` (TOP-LEFT-origin coordinates — the caller
    /// has already applied the page's global flip, D4). Steps: build the SAME
    /// attributed string the overflow check measures, measure it, offset the
    /// frame origin down by half the spare height (vertical centering — D5,
    /// matching `TextSlotContent`'s centered frame) and set its height to
    /// exactly `suggested` so the frame is tightly sized to the text, clip to
    /// the slot, then counter-flip locally around the frame rect because Core
    /// Text draws in bottom-left-origin coordinates, and `CTFrameDraw`.
    /// `topAligned` body text skips the centering offset, and its capitals
    /// touch the top of the box, level with the photos beside it.
    static func draw(_ text: StyledText, style: BookStyle, slotRect: CGRect,
                     renderHeight: Double, topAligned: Bool = false,
                     lineHeight: Double? = nil, in context: CGContext) {
        guard !text.string.isEmpty, slotRect.width > 0, slotRect.height > 0 else { return }
        let attributed = attributedString(for: text, style: style, renderHeight: renderHeight,
                                          lineHeight: lineHeight)
        var slotRect = slotRect
        if topAligned {
            let font = attributed.attribute(NSAttributedString.Key(kCTFontAttributeName as String),
                                            at: 0, effectiveRange: nil) as! CTFont
            let above = CTFontGetAscent(font) - CTFontGetCapHeight(font)
            slotRect.origin.y -= above
            slotRect.size.height += above
        }
        let suggested = suggestedHeight(of: attributed, constrainedToWidth: slotRect.width)
        // The dotted line belongs to the text, so both are centered together.
        let rule = text.isRuled == true ? 0.4 * text.pointSizeFactor * renderHeight : 0
        let spare = max(0, slotRect.height - suggested)
        let frameRect = CGRect(x: slotRect.minX, y: slotRect.minY + (topAligned ? 0 : max(0, spare - rule) / 2),
                               width: slotRect.width, height: slotRect.height - spare)

        context.saveGState()
        context.clip(to: slotRect)
        // Local counter-flip: y → (minY + maxY) − y maps frameRect onto
        // itself with the y-axis pointing up, which is what Core Text needs.
        context.translateBy(x: 0, y: frameRect.minY + frameRect.maxY)
        context.scaleBy(x: 1, y: -1)
        let path = CGPath(rect: frameRect, transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.restoreGState()
        if text.isRuled == true {
            let size = text.pointSizeFactor * renderHeight
            dots(from: CGPoint(x: slotRect.minX, y: min(frameRect.maxY + size * 0.3, slotRect.maxY)), to: slotRect.maxX,
                 size: size, colorHex: text.colorHex, in: context)
        }
    }
}
