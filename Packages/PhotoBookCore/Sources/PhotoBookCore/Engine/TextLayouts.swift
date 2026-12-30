/// What a text box in a text layout holds. A body box starts at the top
/// (`TextSlot.isTopAligned`); a title box centers its lines up and down, like a caption.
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

    static func candidates(aspects: [Double], pageAspect: Double, style: BookStyle,
                           seed: UInt64) -> [LayoutCandidate] {
        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, textPage(style))], seed: seed),
                    opener(style: style, seed: seed)]
        }
        let page = NormRect.full.inset(by: style.pageMargin)
        let tiles = TextTiles.arrangements(aspects: aspects, page: page, pageAspect: pageAspect,
                                           gutter: style.gutter, limit: 10)
        // The tallest text tiles also come with a title on top.
        let titled = tiles.sorted { $0.text.height > $1.text.height }.prefix(3)
        return tiles.map { candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed) }
            + titled.map {
                let (title, body) = split($0.text, top: 0.25, gap: style.gutter)
                return candidate(boxes: $0.photos, [(.title, title), (.body, body)], seed: seed)
            }
    }

    /// A chapter's opening page: its title above room for an intro.
    static func opener(style: BookStyle, seed: UInt64) -> LayoutCandidate {
        titledColumn(style: style, titleShare: 0.4, seed: seed)
    }

    /// The contents page: a short title band, and the list under it.
    static func contents(style: BookStyle) -> LayoutCandidate {
        titledColumn(style: style, titleShare: 0.2, seed: 0)
    }

    /// A title and text in one column in the middle of the page.
    private static func titledColumn(style: BookStyle, titleShare: Double, seed: UInt64) -> LayoutCandidate {
        let page = textPage(style)
        let column = NormRect(x: page.x + page.width * 0.2, y: page.y, width: page.width * 0.6, height: page.height)
        let (title, body) = split(column, top: titleShare, gap: style.gutter * 2)
        return candidate(boxes: [], [(.title, title), (.body, body)], seed: seed)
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

    private static func split(_ r: NormRect, top share: Double, gap: Double) -> (NormRect, NormRect) {
        let h = (r.height - gap) * share
        return (NormRect(x: r.x, y: r.y, width: r.width, height: h),
                NormRect(x: r.x, y: r.y + h + gap, width: r.width, height: r.height - h - gap))
    }
}
