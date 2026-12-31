import Foundation

/// A photo placement on a page. `frame` is page space (0–1 page coords);
/// `crop` is photo space (the visible rect within the photo, normalized to
/// the photo's own bounds).
public struct PhotoSlot: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var frame: NormRect             // position on page
    public var photoID: PhotoID?           // nil = empty slot
    public var crop: NormRect              // visible rect within the photo
    public var isLocked: Bool              // manual edits auto-lock; engine skips locked slots

    public init(
        id: UUID = UUID(),
        frame: NormRect,
        photoID: PhotoID? = nil,
        crop: NormRect = .full,
        isLocked: Bool = false
    ) {
        self.id = id
        self.frame = frame
        self.photoID = photoID
        self.crop = crop
        self.isLocked = isLocked
    }
}

public enum TextAlignment: String, Codable, Sendable {
    case leading, center, trailing, justified
}

/// Rich text styling for a text zone. No UI types — fonts are PostScript
/// names, colors are hex strings, sizes are fractions of page height so
/// text scales across print presets.
public struct StyledText: Codable, Equatable, Sendable {
    public var string: String {
        didSet { if spans != nil, string != oldValue { followString(from: oldValue) } }
    }
    public var fontName: String            // PostScript name; "" = style default
    public var pointSizeFactor: Double     // fraction of page height (scales across presets)
    public var colorHex: String            // "#RRGGBB"
    public var alignment: TextAlignment
    /// Extra space between letters, in ems. nil = none.
    public var tracking: Double?
    /// A dotted line under the text. nil = none.
    public var isRuled: Bool?
    /// Words in capitals at the start ("OPPOSITE", "ABOVE") stand out in the
    /// font of the titles, spaced out. nil = no.
    public var hasLeadIn: Bool?
    /// The first letter is three lines high. nil = no.
    public var hasDropCap: Bool?
    /// Bold, spacing, lists and so on, for the whole box. nil = plain.
    public var format: TextFormat?
    /// Words that look different from the rest, in order. nil = none.
    public var spans: [TextSpan]?

    public init(
        string: String,
        fontName: String = "",
        pointSizeFactor: Double,
        colorHex: String = "#000000",
        alignment: TextAlignment = .leading,
        tracking: Double? = nil,
        isRuled: Bool? = nil,
        hasLeadIn: Bool? = nil,
        hasDropCap: Bool? = nil,
        format: TextFormat? = nil
    ) {
        self.string = string
        self.fontName = fontName
        self.pointSizeFactor = pointSizeFactor
        self.colorHex = colorHex
        self.alignment = alignment
        self.tracking = tracking
        self.isRuled = isRuled
        self.hasLeadIn = hasLeadIn
        self.hasDropCap = hasDropCap
        self.format = format
    }
}

/// The style half of a `StyledText` — everything but the string. Text that
/// carries its string elsewhere (the spine title lives in `Book.title`)
/// stores only this, so the string is never duplicated.
public struct TextStyle: Codable, Equatable, Sendable {
    public var fontName: String            // PostScript name; "" = book default
    public var pointSizeFactor: Double     // fraction of page height (scales across presets)
    public var colorHex: String            // "#RRGGBB"
    public var alignment: TextAlignment
    /// Extra space between letters, in ems. nil = none.
    public var tracking: Double?
    /// A dotted line under the text. nil = none.
    public var isRuled: Bool?
    /// Words in capitals at the start ("OPPOSITE", "ABOVE") stand out in the
    /// font of the titles, spaced out. nil = no.
    public var hasLeadIn: Bool?
    /// The first letter is three lines high. nil = no.
    public var hasDropCap: Bool?
    /// Bold, spacing, lists and so on, for the whole box. nil = plain.
    public var format: TextFormat?

    public init(
        fontName: String = "",
        pointSizeFactor: Double,
        colorHex: String = "#000000",
        alignment: TextAlignment = .leading,
        tracking: Double? = nil,
        isRuled: Bool? = nil,
        hasLeadIn: Bool? = nil,
        hasDropCap: Bool? = nil,
        format: TextFormat? = nil
    ) {
        self.fontName = fontName
        self.pointSizeFactor = pointSizeFactor
        self.colorHex = colorHex
        self.alignment = alignment
        self.tracking = tracking
        self.isRuled = isRuled
        self.hasLeadIn = hasLeadIn
        self.hasDropCap = hasDropCap
        self.format = format
    }
}

extension StyledText {
    /// A styled run from a string plus a style. Purely a different spelling of
    /// the memberwise init — `StyledText`'s stored properties (and therefore
    /// its JSON) are unchanged.
    public init(string: String, style: TextStyle) {
        self.init(string: string, fontName: style.fontName,
                  pointSizeFactor: style.pointSizeFactor,
                  colorHex: style.colorHex, alignment: style.alignment,
                  tracking: style.tracking, isRuled: style.isRuled, hasLeadIn: style.hasLeadIn,
                  hasDropCap: style.hasDropCap, format: style.format)
    }

    /// Everything but the string, as one value.
    public var style: TextStyle {
        get {
            TextStyle(fontName: fontName, pointSizeFactor: pointSizeFactor,
                      colorHex: colorHex, alignment: alignment,
                      tracking: tracking, isRuled: isRuled, hasLeadIn: hasLeadIn,
                      hasDropCap: hasDropCap, format: format)
        }
        set {
            fontName = newValue.fontName
            pointSizeFactor = newValue.pointSizeFactor
            colorHex = newValue.colorHex
            alignment = newValue.alignment
            tracking = newValue.tracking
            isRuled = newValue.isRuled
            hasLeadIn = newValue.hasLeadIn
            hasDropCap = newValue.hasDropCap
            format = newValue.format
        }
    }
}

/// A text zone on a page.
public struct TextSlot: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var frame: NormRect
    public var text: StyledText
    /// Set on all text the user or a design wrote: the engine leaves it alone.
    public var isLocked: Bool
    /// True while the user has locked the box: nothing about it can be
    /// changed. Absent in JSON → nil (back-compat).
    public var isUserLocked: Bool?
    /// True for the text of a text layout, which starts at the top of its box. `nil` = centered
    /// top to bottom, the caption look. Absent in JSON → nil (back-compat).
    public var isTopAligned: Bool?
    /// True for the title of a text layout, which names a chapter. Absent in
    /// JSON → nil (back-compat).
    public var isTitle: Bool?
    /// True for the table of contents: `Book.refreshContents` writes its text.
    /// Absent in JSON → nil (back-compat).
    public var isContents: Bool?
    /// True for text in a white framed box, readable on top of a photo.
    /// Absent in JSON → nil (back-compat).
    public var isBoxed: Bool?
    /// Which of the book's text styles this is, where the flags above don't
    /// say. Absent in JSON → nil (back-compat): a box styled by hand.
    public var role: TextRole?
    /// The sample text a starter template put here. Absent in JSON → nil.
    public var placeholder: String?

    /// True until the user changes a template's sample text.
    public var isPlaceholder: Bool { placeholder != nil && placeholder == text.string }

    public init(
        id: UUID = UUID(),
        frame: NormRect,
        text: StyledText,
        isLocked: Bool = false,
        isTopAligned: Bool? = nil,
        isContents: Bool? = nil,
        isTitle: Bool? = nil,
        isBoxed: Bool? = nil,
        role: TextRole? = nil,
        placeholder: String? = nil
    ) {
        self.id = id
        self.frame = frame
        self.text = text
        self.isLocked = isLocked
        self.isTopAligned = isTopAligned
        self.isContents = isContents
        self.isTitle = isTitle
        self.isBoxed = isBoxed
        self.role = role
        self.placeholder = placeholder
    }

    /// Line height in ems. nil = the font's own, as captions have; the text
    /// of a text layout is set wider, the way books are.
    public var lineHeight: Double? {
        guard isTopAligned == true else { return nil }
        return styleRole == .title ? 1.15 : isContents == true ? 1.5 : role == .caption ? 1.3 : 1.4
    }

    /// The book text style this slot follows; nil for a box styled by hand.
    public var styleRole: TextRole? {
        isContents == true ? nil : isTitle == true ? .title : role ?? (isTopAligned == true ? .body : nil)
    }
}

extension [TextSlot] {
    /// The text to use as the title: the one that is a title, else the largest.
    public var titleIndex: Int? {
        firstIndex { $0.isTitle == true } ?? map(\.text.pointSizeFactor).max().flatMap { size in
            firstIndex { $0.text.pointSizeFactor == size }
        }
    }
}
