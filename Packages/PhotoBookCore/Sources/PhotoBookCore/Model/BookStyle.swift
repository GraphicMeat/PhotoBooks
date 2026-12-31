import Foundation

/// One style consumed by both layout providers and both renderers.
/// Future themes = swap the style, zero relayout.
public struct BookStyle: Equatable, Sendable {
    public var pageMargin: Double          // normalized (fraction of min page dimension)
    public var gutter: Double              // normalized spacing between slots
    public var cornerRadius: Double        // normalized; 0 = square corners
    public var backgroundColorHex: String
    public var defaultFontName: String
    public var edgeStyle: EdgeStyle        // whole-book edge mode; default .framed
    public var photoOrder: PhotoOrder      // capture-date direction; default .oldestFirst
    /// Text styles the user changed, by `TextRole`; nil = all as they come.
    public var textStyles: [String: TextStyle]?
    /// nil = the plain page numbers of a book with a contents page.
    public var footer: FooterStyle?

    public init(
        pageMargin: Double,
        gutter: Double,
        cornerRadius: Double,
        backgroundColorHex: String,
        defaultFontName: String,
        edgeStyle: EdgeStyle = .framed,
        photoOrder: PhotoOrder = .oldestFirst,
        textStyles: [String: TextStyle]? = nil,
        footer: FooterStyle? = nil
    ) {
        self.pageMargin = pageMargin
        self.gutter = gutter
        self.cornerRadius = cornerRadius
        self.backgroundColorHex = backgroundColorHex
        self.defaultFontName = defaultFontName
        self.edgeStyle = edgeStyle
        self.photoOrder = photoOrder
        self.textStyles = textStyles
        self.footer = footer
    }

    /// The book's style for a kind of text.
    public func text(_ role: TextRole, pageHeight: Double) -> TextStyle {
        if let changed = textStyles?[role.rawValue] { return changed }
        var style = role.style(pageHeight: pageHeight)
        style.colorHex = inkColorHex
        return style
    }

    /// The color of text nobody gave one: it reads on the book's background.
    public var inkColorHex: String { Self.contrastingColorHex(on: backgroundColorHex) }

    /// Black or white, whichever contrasts with `hex` (WCAG relative
    /// luminance with sRGB linearization; threshold 0.179 — the luminance at
    /// which black and white text have equal contrast ratio).
    public static func contrastingColorHex(on hex: String) -> String {
        let value = UInt32(hex.trimmingPrefix("#"), radix: 16) ?? 0
        func linearized(_ shift: UInt32) -> Double {
            let v = Double((value >> shift) & 0xFF) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearized(16) + 0.7152 * linearized(8) + 0.0722 * linearized(0) > 0.179 ? "#000000" : "#FFFFFF"
    }

    /// What letters are typed on away from their page: the page's color, or
    /// black or white where they would vanish, as white letters of a photo do.
    public static func typingBackgroundHex(page: String, text: String) -> String {
        let readable = contrastingColorHex(on: text)
        return contrastingColorHex(on: page) == readable ? readable : page
    }

    func bodyPoints(pageHeight: Double) -> Double {
        text(.body, pageHeight: pageHeight).pointSizeFactor * pageHeight * 72
    }

    public static let standard = BookStyle(
        pageMargin: 0.05,
        gutter: 0.02,
        cornerRadius: 0,
        backgroundColorHex: "#FFFFFF",
        defaultFontName: "HelveticaNeue"
    )
}

// MARK: - Codable (explicit: new "edgeStyle" key, with back-compat migration
// from the legacy "borderless" Bool. Old JSON with neither key → .framed.)
extension BookStyle: Codable {
    enum CodingKeys: String, CodingKey {
        case pageMargin, gutter, cornerRadius, backgroundColorHex, defaultFontName
        case edgeStyle, photoOrder, textStyles, footer
        case borderless   // legacy, decode-only
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pageMargin           = try c.decode(Double.self,  forKey: .pageMargin)
        gutter               = try c.decode(Double.self,  forKey: .gutter)
        cornerRadius         = try c.decode(Double.self,  forKey: .cornerRadius)
        backgroundColorHex   = try c.decode(String.self,  forKey: .backgroundColorHex)
        defaultFontName      = try c.decode(String.self,  forKey: .defaultFontName)
        photoOrder = try c.decodeIfPresent(PhotoOrder.self, forKey: .photoOrder) ?? .oldestFirst
        textStyles = try c.decodeIfPresent([String: TextStyle].self, forKey: .textStyles)
        footer     = try c.decodeIfPresent(FooterStyle.self, forKey: .footer)
        if let style = try c.decodeIfPresent(EdgeStyle.self, forKey: .edgeStyle) {
            edgeStyle = style
        } else {
            // Legacy migration: borderless:true → .borderless, else → .framed.
            let legacy = try c.decodeIfPresent(Bool.self, forKey: .borderless) ?? false
            edgeStyle = legacy ? .borderless : .framed
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pageMargin,         forKey: .pageMargin)
        try c.encode(gutter,             forKey: .gutter)
        try c.encode(cornerRadius,       forKey: .cornerRadius)
        try c.encode(backgroundColorHex, forKey: .backgroundColorHex)
        try c.encode(defaultFontName,    forKey: .defaultFontName)
        try c.encode(edgeStyle,          forKey: .edgeStyle)
        try c.encode(photoOrder,         forKey: .photoOrder)
        try c.encodeIfPresent(textStyles, forKey: .textStyles)
        try c.encodeIfPresent(footer,     forKey: .footer)
        // legacy "borderless" key intentionally not re-emitted.
    }
}

/// What stands in the bottom margin of the pages.
public struct FooterStyle: Codable, Equatable, Sendable {
    public enum Pages: String, Codable, CaseIterable, Sendable { case all, odd, even, none }
    public enum Name: String, Codable, CaseIterable, Sendable { case none, bookTitle, section }

    /// The pages with a footer, by their number.
    public var pages: Pages
    /// The name next to the number on left-hand and right-hand pages.
    public var leftName: Name
    public var rightName: Name
    /// A dotted line from the number to the name, or to the end of the column.
    public var isDotted: Bool
    public var firstNumber: Int

    public init(pages: Pages = .all, leftName: Name = .bookTitle, rightName: Name = .section,
                isDotted: Bool = true, firstNumber: Int = 1) {
        self.pages = pages
        self.leftName = leftName
        self.rightName = rightName
        self.isDotted = isDotted
        self.firstNumber = firstNumber
    }
}
