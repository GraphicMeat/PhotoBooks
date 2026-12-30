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
    case leading, center, trailing
}

/// Rich text styling for a text zone. No UI types — fonts are PostScript
/// names, colors are hex strings, sizes are fractions of page height so
/// text scales across print presets.
public struct StyledText: Codable, Equatable, Sendable {
    public var string: String
    public var fontName: String            // PostScript name; "" = style default
    public var pointSizeFactor: Double     // fraction of page height (scales across presets)
    public var colorHex: String            // "#RRGGBB"
    public var alignment: TextAlignment

    public init(
        string: String,
        fontName: String = "",
        pointSizeFactor: Double,
        colorHex: String = "#000000",
        alignment: TextAlignment = .leading
    ) {
        self.string = string
        self.fontName = fontName
        self.pointSizeFactor = pointSizeFactor
        self.colorHex = colorHex
        self.alignment = alignment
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

    public init(
        fontName: String = "",
        pointSizeFactor: Double,
        colorHex: String = "#000000",
        alignment: TextAlignment = .leading
    ) {
        self.fontName = fontName
        self.pointSizeFactor = pointSizeFactor
        self.colorHex = colorHex
        self.alignment = alignment
    }
}

extension StyledText {
    /// A styled run from a string plus a style. Purely a different spelling of
    /// the memberwise init — `StyledText`'s stored properties (and therefore
    /// its JSON) are unchanged.
    public init(string: String, style: TextStyle) {
        self.init(string: string, fontName: style.fontName,
                  pointSizeFactor: style.pointSizeFactor,
                  colorHex: style.colorHex, alignment: style.alignment)
    }

    /// Everything but the string, as one value.
    public var style: TextStyle {
        get {
            TextStyle(fontName: fontName, pointSizeFactor: pointSizeFactor,
                      colorHex: colorHex, alignment: alignment)
        }
        set {
            fontName = newValue.fontName
            pointSizeFactor = newValue.pointSizeFactor
            colorHex = newValue.colorHex
            alignment = newValue.alignment
        }
    }
}

/// A text zone on a page.
public struct TextSlot: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var frame: NormRect
    public var text: StyledText
    public var isLocked: Bool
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

    public init(
        id: UUID = UUID(),
        frame: NormRect,
        text: StyledText,
        isLocked: Bool = false,
        isTopAligned: Bool? = nil,
        isContents: Bool? = nil,
        isTitle: Bool? = nil,
        isBoxed: Bool? = nil
    ) {
        self.id = id
        self.frame = frame
        self.text = text
        self.isLocked = isLocked
        self.isTopAligned = isTopAligned
        self.isContents = isContents
        self.isTitle = isTitle
        self.isBoxed = isBoxed
    }

    /// Line height in ems. nil = the font's own, as captions have; the text
    /// of a text layout is set wider, the way books are.
    public var lineHeight: Double? {
        guard isTopAligned == true else { return nil }
        return isTitle == true ? 1.15 : isContents == true ? 1.5 : 1.4
    }
}
