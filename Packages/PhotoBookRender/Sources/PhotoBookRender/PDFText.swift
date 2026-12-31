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
        let attributed = NSMutableAttributedString(string: text.string)
        for run in text.runs {
            let font = font(run.format, style: style, size: size)
            let c = ColorHex.components(run.format.colorHex ?? text.colorHex)
            var attributes: [NSAttributedString.Key: Any] = [
                fontKey: font,
                colorKey: CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1),
            ]
            if let tracking = text.tracking { attributes[kernKey] = tracking * CTFontGetSize(font) }
            if run.format.isUnderlined == true { attributes[underlineKey] = CTUnderlineStyle.single.rawValue }
            if run.format.isStruckThrough == true { attributes[strikeKey] = CTUnderlineStyle.single.rawValue }
            attributed.addAttributes(attributes, range: NSRange(run.range))
        }
        let characters = text.string as NSString, markers = text.listMarkers
        var at = 0
        while at < characters.length {
            let range = characters.paragraphRange(for: NSRange(location: at, length: 0)), format = text.format(at: at)
            let font = font(format, style: style, size: size), em = CTFontGetSize(font)
            // Added between lines, so the first one stays at the top of the box.
            let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
            let line = (lineHeight.map { max(natural, $0 * em) } ?? natural) * (format.lineSpacing ?? 1)
            // All paragraphs of a list are set in, also an empty one that has no sign yet.
            let gap = format.list.map { listGap($0) * em } ?? 0
            attributed.addAttribute(paragraphKey, value: paragraphStyle(
                format.alignment ?? .leading, lineSpacing: max(0, line - natural),
                before: (format.spaceBefore ?? 0) * renderHeight, after: (format.spaceAfter ?? 0) * renderHeight,
                indent: (format.indent ?? 0) * renderHeight + gap), range: range)
            if let marker = markers[at] {
                let sign = NSAttributedString(string: marker, attributes: [
                    fontKey: font, colorKey: attributed.attribute(colorKey, at: at, effectiveRange: nil)!,
                ])
                attributed.addAttribute(markerKey, value: Marker(sign: sign, gap: gap), range: NSRange(location: at, length: 1))
            }
            if at == 0, text.hasDropCap == true, format.list ?? TextList.none == TextList.none, characters.character(at: 0) != 10 {
                attributed.addAttribute(dropCapKey, value: max(natural, line),
                                        range: characters.rangeOfComposedCharacterSequence(at: 0))
            }
            at = NSMaxRange(range)
        }
        let name = text.fontName.isEmpty ? style.defaultFontName : text.fontName
        let lead = text.hasLeadIn == true ? leadIn(of: text.string) : 0
        if lead > 0 {
            let title = style.textStyles?[TextRole.title.rawValue]?.fontName ?? TextRole.fontName
            let leadFont = CTFontCreateWithName((title.isEmpty ? style.defaultFontName : title) as CFString, size * 0.85, nil)
            attributed.addAttributes([fontKey: leadFont, kernKey: 0.12 * size], range: NSRange(location: 0, length: lead))
        }
        // In book text an empty line between paragraphs is half as high.
        if lineHeight != nil {
            let half = CTFontCreateWithName(name as CFString, size * 0.4, nil)
            for i in 1..<max(1, characters.length) where characters.character(at: i) == 10
                && characters.character(at: i - 1) == 10 {
                attributed.addAttribute(fontKey, value: half, range: NSRange(location: i, length: 1))
            }
        }
        return attributed
    }

    static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    static let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    static let paragraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)
    static let kernKey = NSAttributedString.Key(kCTKernAttributeName as String)
    static let underlineKey = NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)
    /// Core Text has no line through letters; `drawExtras` draws it. The name
    /// is AppKit's and UIKit's, whose text views know it.
    static let strikeKey = NSAttributedString.Key("NSStrikethrough")
    /// On the first letter of a list's paragraph: its `Marker`.
    static let markerKey = NSAttributedString.Key("PhotoBooksMarker")
    /// On a first letter that is three lines high: the distance of the lines.
    static let dropCapKey = NSAttributedString.Key("PhotoBooksDropCap")

    /// The sign before a paragraph of a list, `gap` left of its text.
    struct Marker {
        var sign: NSAttributedString
        var gap: Double
    }

    /// Room for a list's sign, in ems.
    private static func listGap(_ list: TextList) -> Double {
        switch list {
        case .none: 0
        case .bullet, .dash: 1.2
        case .number: 1.8
        }
    }

    /// The font of `format`, bold or italic where the family has such a face.
    static func font(_ format: TextFormat, style: BookStyle, size: Double) -> CTFont {
        let name = format.fontName ?? ""
        var font = CTFontCreateWithName((name.isEmpty ? style.defaultFontName : name) as CFString, size * (format.sizeScale ?? 1), nil)
        for (wanted, trait) in [(format.isBold, CTFontSymbolicTraits.traitBold), (format.isItalic, .traitItalic)] {
            guard let wanted, CTFontGetSymbolicTraits(font).contains(trait) != wanted else { continue }
            font = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, wanted ? trait : [], trait) ?? font
        }
        return font
    }

    private static func paragraphStyle(_ alignment: PhotoBookCore.TextAlignment, lineSpacing: Double, before: Double, after: Double,
                                       indent: Double) -> CTParagraphStyle {
        var alignment: CTTextAlignment = switch alignment {
        case .leading: .natural
        case .center: .center
        case .trailing: .right
        case .justified: .justified
        }
        let lengths: [(CTParagraphStyleSpecifier, Double)] = [
            (.lineSpacingAdjustment, lineSpacing), (.paragraphSpacingBefore, before), (.paragraphSpacing, after),
            (.firstLineHeadIndent, indent), (.headIndent, indent),
        ]
        let values = lengths.map { CGFloat($0.1) }
        return withUnsafeBytes(of: &alignment) { alignment in
            values.withUnsafeBufferPointer { values in
                let settings = [CTParagraphStyleSetting(spec: .alignment, valueSize: alignment.count, value: alignment.baseAddress!)]
                    + lengths.indices.map {
                        CTParagraphStyleSetting(spec: lengths[$0].0, valueSize: MemoryLayout<CGFloat>.size, value: values.baseAddress! + $0)
                    }
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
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

    /// A first letter three lines high, and the corner of the box it takes.
    private struct DropCap {
        var line: CTLine
        var length: Int
        var corner: CGSize
        /// From the top of the box down to where the letter stands.
        var baseline: Double
        /// The three lines, as high as they are.
        var height: Double

        init?(_ attributed: NSAttributedString) {
            var range = NSRange()
            guard attributed.length > 0,
                  let pitch = attributed.attribute(dropCapKey, at: 0, effectiveRange: &range) as? Double else { return nil }
            let font = attributed.attribute(fontKey, at: 0, effectiveRange: nil) as! CTFont, cap = CTFontGetCapHeight(font)
            guard cap > 0 else { return nil }
            let large = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * (2 * pitch + cap) / cap, nil, nil)
            line = CTLineCreateWithAttributedString(NSAttributedString(
                string: attributed.attributedSubstring(from: range).string,
                attributes: [fontKey: large, colorKey: attributed.attribute(colorKey, at: 0, effectiveRange: nil)!]))
            length = range.length
            corner = CGSize(width: CTLineGetTypographicBounds(line, nil, nil, nil) + 0.3 * CTFontGetSize(font), height: 2.5 * pitch)
            baseline = CTFontGetAscent(font) + 2 * pitch
            height = baseline + CTFontGetDescent(font)
        }
    }

    /// The text set in `rect` (y pointing up), around its large first letter.
    private static func frame(_ attributed: NSAttributedString, in rect: CGRect) -> CTFrame {
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        guard let drop = DropCap(attributed) else {
            return CTFramesetterCreateFrame(framesetter, CFRange(), CGPath(rect: rect, transform: nil), nil)
        }
        let around = frame(framesetter, in: rect, around: drop, gap: 0), corner = rect.maxY - drop.corner.height
        // A list's sign beside the letter would stand on it: Core Text sets a
        // paragraph in from the box's edge, not from the letter's.
        let gap = lines(of: around).compactMap { line, origin -> Double? in
            let range = CTLineGetStringRange(line)
            guard range.length > 0, origin.y > corner else { return nil }
            return (attributed.attribute(markerKey, at: range.location, effectiveRange: nil) as? Marker)?.gap
        }.max()
        return gap.map { frame(framesetter, in: rect, around: drop, gap: $0) } ?? around
    }

    private static func frame(_ framesetter: CTFramesetter, in rect: CGRect, around drop: DropCap, gap: Double) -> CTFrame {
        let path = CGMutablePath(), x = min(rect.minX + drop.corner.width + gap, rect.maxX), y = max(rect.maxY - drop.corner.height, rect.minY)
        path.addLines(between: [CGPoint(x: x, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY),
                                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: y), CGPoint(x: x, y: y)])
        path.closeSubpath()
        return CTFramesetterCreateFrame(framesetter, CFRange(location: drop.length, length: 0), path, nil)
    }

    private static func lines(of frame: CTFrame) -> [(line: CTLine, origin: CGPoint)] {
        let lines = CTFrameGetLines(frame) as! [CTLine], corner = CTFrameGetPath(frame).boundingBox.origin
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        return zip(lines, origins).map { ($0, CGPoint(x: $1.x + corner.x, y: $1.y + corner.y)) }
    }

    /// Height Core Text needs to lay the whole string out at `width`.
    static func suggestedHeight(of attributed: NSAttributedString,
                                constrainedToWidth width: Double) -> Double {
        if let drop = DropCap(attributed) {
            // Core Text's own measuring knows only boxes without a corner cut out.
            let tall = 20_000.0
            guard let last = lines(of: frame(attributed, in: CGRect(x: 0, y: 0, width: width, height: tall))).last else { return drop.height }
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(last.line, nil, &descent, nil)
            return max(drop.height, (tall - last.origin.y + descent).rounded(.up) + 1)
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil)
        return size.height
    }

    /// How many UTF-16 units of the text a box of `size` holds.
    static func fittingLength(of attributed: NSAttributedString, in size: CGSize) -> Int {
        if let drop = DropCap(attributed) {
            return drop.length + CTFrameGetVisibleStringRange(frame(attributed, in: CGRect(origin: .zero, size: size))).length
        }
        var fits = CFRange()
        CTFramesetterSuggestFrameSizeWithConstraints(
            CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0), nil, size, &fits)
        return fits.length
    }

    /// What Core Text leaves out: list signs, lines through letters, and the
    /// large first letter.
    private static func drawExtras(_ frame: CTFrame, of attributed: NSAttributedString, in rect: CGRect, context: CGContext) {
        if let drop = DropCap(attributed) {
            context.textPosition = CGPoint(x: rect.minX, y: rect.maxY - drop.baseline)
            CTLineDraw(drop.line, context)
        }
        for (line, origin) in lines(of: frame) {
            let range = CTLineGetStringRange(line)
            guard range.length > 0 else { continue }
            if let marker = attributed.attribute(markerKey, at: range.location, effectiveRange: nil) as? Marker {
                context.textPosition = CGPoint(x: origin.x - marker.gap, y: origin.y)
                CTLineDraw(CTLineCreateWithAttributedString(marker.sign), context)
            }
            attributed.enumerateAttributes(in: NSRange(location: range.location, length: range.length)) { attributes, letters, _ in
                guard attributes[strikeKey] != nil else { return }
                let font = attributes[fontKey] as! CTFont, thickness = max(CTFontGetUnderlineThickness(font), CTFontGetSize(font) * 0.05)
                let start = CTLineGetOffsetForStringIndex(line, letters.location, nil), end = CTLineGetOffsetForStringIndex(line, NSMaxRange(letters), nil)
                context.setFillColor(attributes[colorKey] as! CGColor)
                context.fill(CGRect(x: origin.x + start, y: origin.y + (CTFontGetXHeight(font) - thickness) / 2, width: end - start, height: thickness))
            }
        }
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
            let font = attributed.attribute(fontKey, at: 0, effectiveRange: nil) as! CTFont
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
        let frame = frame(attributed, in: frameRect)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        drawExtras(frame, of: attributed, in: frameRect, context: context)
        context.restoreGState()
        if text.isRuled == true {
            let size = text.pointSizeFactor * renderHeight
            dots(from: CGPoint(x: slotRect.minX, y: min(frameRect.maxY + size * 0.3, slotRect.maxY)), to: slotRect.maxX,
                 size: size, colorHex: text.colorHex, in: context)
        }
    }
}
