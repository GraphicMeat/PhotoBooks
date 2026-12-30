/// What a text box in a text layout holds. Both start at the top of their box
/// (`TextSlot.isTopAligned`), level with the photos beside them.
public enum TextRole: Sendable, Equatable {
    case title, body

    /// Sizes are print points, so a small book gets readable text too.
    public func style(pageHeight: Double) -> TextStyle {
        switch self {
        case .title: TextStyle(pointSizeFactor: 28 / (pageHeight * 72))
        case .body: TextStyle(pointSizeFactor: 11 / (pageHeight * 72))
        }
    }
}

/// Page layouts built around text: a tile of text in a masonry of whole,
/// uncropped photos, or a page of text alone. Pure and deterministic.
enum TextLayouts {

    /// `texts` = how many texts the page has: two need a title box each time.
    static func candidates(aspects: [Double], pageAspect: Double, pageHeight: Double, style: BookStyle,
                           seed: UInt64, texts: Int) -> [LayoutCandidate] {
        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, textPage(style))], seed: seed),
                    opener(style: style, pageHeight: pageHeight, seed: seed)]
        }
        let page = NormRect.full.inset(by: style.pageMargin)
        let tiles = TextTiles.arrangements(aspects: aspects, page: page, pageAspect: pageAspect,
                                           gutter: style.gutter, limit: 10)
        // The tallest text tiles also come with a title on top.
        let titled = texts > 1 ? tiles : Array(tiles.sorted { $0.text.height > $1.text.height }.prefix(3))
        return tiles.map { candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed) }
            + titled.map { self.titled($0.text, boxes: $0.photos, style: style, pageHeight: pageHeight, seed: seed) }
    }

    /// A chapter's opening page: its title a little down the page, above room
    /// for an intro.
    static func opener(style: BookStyle, pageHeight: Double, seed: UInt64) -> LayoutCandidate {
        titled(column(style, from: 0.25), boxes: [], style: style, pageHeight: pageHeight, seed: seed)
    }

    /// The contents page: the title, and the list under it.
    static func contents(style: BookStyle, pageHeight: Double) -> LayoutCandidate {
        titled(column(style, from: 0), boxes: [], style: style, pageHeight: pageHeight, seed: 0)
    }

    /// A column of readable width in the middle of the page.
    private static func column(_ style: BookStyle, from top: Double) -> NormRect {
        let page = textPage(style)
        return NormRect(x: page.x + page.width * 0.2, y: page.y + page.height * top,
                        width: page.width * 0.6, height: page.height * (1 - top))
    }

    /// `area` with room for two title lines on top, and the text under it.
    private static func titled(_ area: NormRect, boxes: [NormRect], style: BookStyle,
                               pageHeight: Double, seed: UInt64) -> LayoutCandidate {
        let points = TextRole.title.style(pageHeight: pageHeight).pointSizeFactor
        let height = min(points * 1.25 * 2, area.height * 0.4)
        let bodyY = area.y + height + style.gutter
        return candidate(boxes: boxes, [
            (.title, NormRect(x: area.x, y: area.y, width: area.width, height: height)),
            (.body, NormRect(x: area.x, y: bodyY, width: area.width, height: area.maxY - bodyY)),
        ], seed: seed)
    }

    private static func textPage(_ style: BookStyle) -> NormRect {
        NormRect.full.inset(by: style.pageMargin * 2)
    }

    private static func candidate(boxes: [NormRect], _ texts: [(TextRole, NormRect)],
                                  seed: UInt64) -> LayoutCandidate {
        LayoutCandidate(origin: .generated(GeneratedLayoutParams(seed: seed, boxes: boxes)),
                        photoSlotFrames: boxes, textSlotFrames: texts.map(\.1),
                        textRoles: texts.map(\.0))
    }
}
