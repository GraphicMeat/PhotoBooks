import Foundation

/// The list a paragraph belongs to. `none` = no list, inside a box that is one.
public enum TextList: String, Codable, CaseIterable, Sendable {
    case none, bullet, dash, number
}

/// How letters and paragraphs look; nil = as the text around them. The look of
/// a whole box has its font, size, color and alignment in `StyledText` itself.
public struct TextFormat: Codable, Equatable, Sendable {
    // Letters
    public var fontName: String?
    /// Size as a share of the box's own, so all of it scales together.
    public var sizeScale: Double?
    public var colorHex: String?
    /// Bold and italic on top of the font; nil = as the font is.
    public var isBold: Bool?
    public var isItalic: Bool?
    public var isUnderlined: Bool?
    public var isStruckThrough: Bool?
    // Paragraphs
    public var alignment: TextAlignment?
    /// Times the line height the text has by itself.
    public var lineSpacing: Double?
    /// Fractions of the page height, as text sizes are.
    public var spaceBefore: Double?
    public var spaceAfter: Double?
    public var indent: Double?
    public var list: TextList?

    public init(isBold: Bool? = nil, isItalic: Bool? = nil) {
        self.isBold = isBold
        self.isItalic = isItalic
    }

    /// `other`'s look where it has one, else this one's.
    public func merging(_ other: TextFormat?) -> TextFormat {
        guard let other else { return self }
        var merged = self
        func take<Value>(_ path: WritableKeyPath<TextFormat, Value?>) {
            if let value = other[keyPath: path] { merged[keyPath: path] = value }
        }
        take(\.fontName); take(\.sizeScale); take(\.colorHex)
        take(\.isBold); take(\.isItalic); take(\.isUnderlined); take(\.isStruckThrough)
        take(\.alignment); take(\.lineSpacing); take(\.spaceBefore); take(\.spaceAfter); take(\.indent); take(\.list)
        return merged
    }

    /// True for what a paragraph has as a whole.
    public static func isOfParagraph(_ path: AnyKeyPath) -> Bool {
        [\TextFormat.alignment, \TextFormat.lineSpacing, \TextFormat.spaceBefore, \TextFormat.spaceAfter,
         \TextFormat.indent, \TextFormat.list].contains(path)
    }

    /// nil when there is nothing in it. Off is the same as not on, except for
    /// bold and italic, which a font may have by itself.
    var stored: TextFormat? {
        var format = self
        if format.isUnderlined == false { format.isUnderlined = nil }
        if format.isStruckThrough == false { format.isStruckThrough = nil }
        if format.list == TextList.none { format.list = nil }
        return format == TextFormat() ? nil : format
    }
}

/// Letters that look different from the rest of their box. Positions count
/// UTF-16 units, as Core Text and the text views do.
public struct TextSpan: Codable, Equatable, Sendable {
    public var start: Int
    public var length: Int
    public var format: TextFormat

    public var range: Range<Int> { start..<(start + max(0, length)) }

    public init(_ range: Range<Int>, _ format: TextFormat) {
        start = range.lowerBound
        length = range.count
        self.format = format
    }
}

extension StyledText {
    private var length: Int { string.utf16.count }

    /// The look of the whole box, with everything a box always has filled in.
    public var boxFormat: TextFormat {
        var box = TextFormat()
        box.fontName = fontName
        box.sizeScale = 1
        box.colorHex = colorHex
        box.alignment = alignment
        return box.merging(format)
    }

    /// How the letter at `index` looks; past the end, the last one.
    public func format(at index: Int) -> TextFormat {
        let index = max(0, min(index, length - 1))
        return boxFormat.merging(spans?.first { $0.range.contains(index) }?.format)
    }

    /// The text in pieces that look the same all through.
    public var runs: [(range: Range<Int>, format: TextFormat)] {
        let box = boxFormat, end = length
        var runs: [(range: Range<Int>, format: TextFormat)] = [], at = 0
        for span in spans ?? [] {
            // A damaged file must not crash the drawing.
            let range = span.range.clamped(to: at..<max(at, end))
            guard !range.isEmpty else { continue }
            if range.lowerBound > at { runs.append((at..<range.lowerBound, box)) }
            runs.append((range, box.merging(span.format)))
            at = range.upperBound
        }
        if at < end { runs.append((at..<end, box)) }
        return runs
    }

    /// The whole paragraphs that `range` touches.
    public func paragraphs(around range: Range<Int>) -> Range<Int> {
        let text = string as NSString, range = range.clamped(to: 0..<length)
        let found = text.paragraphRange(for: NSRange(location: range.lowerBound, length: range.count))
        return found.location..<(found.location + found.length)
    }

    /// Changes one thing about the look of `range`; nil = of the whole box.
    public mutating func set<Value: Equatable>(_ path: WritableKeyPath<TextFormat, Value?>, _ value: Value?, in range: Range<Int>? = nil) {
        guard var range = range?.clamped(to: 0..<length) else { return setBox(path, value) }
        if TextFormat.isOfParagraph(path) { range = paragraphs(around: range) }
        if range == 0..<length { return setBox(path, value) }
        let value = value == boxFormat[keyPath: path] ? nil : value
        var changed: [TextSpan] = [], at = range.lowerBound
        func add(_ piece: Range<Int>, _ format: TextFormat) {
            guard !piece.isEmpty, format != TextFormat() else { return }
            if let last = changed.last, last.range.upperBound == piece.lowerBound, last.format == format {
                changed[changed.count - 1].length += piece.count
            } else {
                changed.append(TextSpan(piece, format))
            }
        }
        func restyled(_ format: TextFormat) -> TextFormat {
            var format = format
            format[keyPath: path] = value
            return format
        }
        for span in spans ?? [] {
            let inside = span.range.clamped(to: range)
            guard !inside.isEmpty else {
                if span.start >= range.upperBound { add(at..<range.upperBound, restyled(TextFormat())); at = range.upperBound }
                add(span.range, span.format)
                continue
            }
            add(span.start..<inside.lowerBound, span.format)
            add(at..<inside.lowerBound, restyled(TextFormat()))
            add(inside, restyled(span.format))
            add(inside.upperBound..<span.range.upperBound, span.format)
            at = max(at, inside.upperBound)
        }
        if at < range.upperBound { add(at..<range.upperBound, restyled(TextFormat())) }
        spans = changed.isEmpty ? nil : changed
    }

    private mutating func setBox<Value: Equatable>(_ path: WritableKeyPath<TextFormat, Value?>, _ value: Value?) {
        for index in (spans ?? []).indices { spans![index].format[keyPath: path] = nil }
        spans?.removeAll { $0.format == TextFormat() }
        if spans?.isEmpty == true { spans = nil }
        switch (path as AnyKeyPath, value) {
        case (\TextFormat.fontName, let name): fontName = name as? String ?? ""
        case (\TextFormat.sizeScale, let scale): pointSizeFactor *= scale as? Double ?? 1
        case (\TextFormat.colorHex, let hex): if let hex = hex as? String { colorHex = hex }
        case (\TextFormat.alignment, let side): alignment = side as? TextAlignment ?? .leading
        default:
            var box = format ?? TextFormat()
            box[keyPath: path] = value
            format = box.stored
        }
    }

    /// Makes what differs between two looks so in `range`.
    public mutating func change(from old: TextFormat, to new: TextFormat, in range: Range<Int>? = nil) {
        func take<Value: Equatable>(_ path: WritableKeyPath<TextFormat, Value?>) {
            if old[keyPath: path] != new[keyPath: path] { set(path, new[keyPath: path], in: range) }
        }
        take(\.fontName); take(\.sizeScale); take(\.colorHex)
        take(\.isBold); take(\.isItalic); take(\.isUnderlined); take(\.isStruckThrough)
        take(\.alignment); take(\.lineSpacing); take(\.spaceBefore); take(\.spaceAfter); take(\.indent); take(\.list)
    }

    /// Writes `new` in place of `range`. It looks like the text before it.
    public mutating func replace(_ range: Range<Int>, with new: String) {
        let range = range.clamped(to: 0..<length)
        let changed = (string as NSString).replacingCharacters(in: NSRange(location: range.lowerBound, length: range.count), with: new)
        let moved = Self.moved(spans, in: Array(string.utf16), range, by: new.utf16.count)
        string = changed
        spans = moved
    }

    /// Keeps looks on their letters when `old` became `string` in one place.
    mutating func followString(from old: String) {
        let old = Array(old.utf16), new = Array(string.utf16), least = min(old.count, new.count)
        var head = zip(old, new).prefix { $0 == $1 }.count
        var tail = zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count
        // The end of a text cut in two may start like the whole.
        if tail == least { head = 0 } else { tail = min(tail, least - head) }
        spans = Self.moved(spans, in: old, head..<(old.count - tail), by: new.count - tail - head)
    }

    /// `spans` after `count` units took the place of `range` in `text`. New
    /// text looks like the first letter it replaces, else like the one before
    /// it, or the one after it at the start of a paragraph.
    private static func moved(_ spans: [TextSpan]?, in text: [UInt16], _ range: Range<Int>, by count: Int) -> [TextSpan]? {
        let a = range.lowerBound, b = range.upperBound
        let startsParagraph = a < text.count && (a == 0 || text[a - 1] == 10)
        let takesNext = !range.isEmpty || startsParagraph
        let moved = (spans ?? []).compactMap { span -> TextSpan? in
            let start = span.start, end = span.range.upperBound
            let isBefore = takesNext ? end <= a : end < a
            let newStart = start < a || (start == a && takesNext) ? start : start < b ? a + count : start - range.count + count
            let newEnd = isBefore ? end : end <= b ? a + count : end - range.count + count
            return newEnd > newStart ? TextSpan(newStart..<newEnd, span.format) : nil
        }
        return moved.isEmpty ? nil : moved
    }

    /// What stands before the paragraphs of a list, by where they start. A
    /// paragraph outside the list starts the numbers again.
    public var listMarkers: [Int: String] {
        guard format?.list != nil || spans?.contains(where: { $0.format.list != nil }) == true else { return [:] }
        var markers: [Int: String] = [:], at = 0, number = 0
        for paragraph in string.components(separatedBy: "\n") {
            if !paragraph.isEmpty {
                let list = format(at: at).list ?? TextList.none
                number = list == .number ? number + 1 : 0
                switch list {
                case .none: break
                case .bullet: markers[at] = "•"
                case .dash: markers[at] = "–"
                case .number: markers[at] = "\(number)."
                }
            }
            at += paragraph.utf16.count + 1
        }
        return markers
    }
}

extension TextStyle {
    /// `format`, plain when there is none.
    public var formatting: TextFormat {
        get { format ?? TextFormat() }
        set { format = newValue.stored }
    }
}
