/// What a text box in a text layout holds. Both start at the top of their box
/// (`TextSlot.isTopAligned`), level with the photos beside them.
public enum TextRole: Sendable, Equatable {
    case title, body

    /// A book face, on every Mac, iPhone and iPad.
    public static let fontName = "Baskerville"

    /// Sizes are print points, so a small book gets readable text too.
    public func style(pageHeight: Double) -> TextStyle {
        switch self {
        case .title: TextStyle(fontName: Self.fontName, pointSizeFactor: 22 / (pageHeight * 72))
        case .body: TextStyle(fontName: Self.fontName, pointSizeFactor: 12 / (pageHeight * 72))
        }
    }
}

/// Page layouts built around text: a tile of text in a masonry of whole,
/// uncropped photos, or a page of text alone. Pure and deterministic.
enum TextLayouts {

    /// `texts` = how many texts the page has: two need a title box each time.
    static func candidates(aspects: [Double], pageSize: SizeInches, style: BookStyle,
                           seed: UInt64, texts: Int) -> [LayoutCandidate] {
        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, column(style, pageSize, from: 0))], seed: seed),
                    opener(style: style, pageSize: pageSize, seed: seed)]
        }
        // Pages with text get the wider margins of a book: 8% of the
        // shorter side, or the book's own if that is more.
        let margin = max(style.pageMargin, 0.08), aspect = pageSize.aspectRatio
        let page = NormRect(x: margin / max(1, aspect), y: margin * min(1, aspect),
                            width: 1 - 2 * margin / max(1, aspect), height: 1 - 2 * margin * min(1, aspect))
        let tiles = TextTiles.arrangements(aspects: aspects, page: page, pageAspect: pageSize.aspectRatio,
                                           gutter: style.gutter, limit: 10)
        // The tallest text tiles also come with a title on top.
        let titled = texts > 1 ? tiles : Array(tiles.sorted { $0.text.height > $1.text.height }.prefix(3))
        let quiet = quiet(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter)
        return (quiet + tiles).map { candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed) }
            + (texts > 1 ? quiet + titled : titled).map { self.titled($0.text, boxes: $0.photos, style: style, pageHeight: pageSize.height, seed: seed) }
    }

    /// The way photographers' books show one photo, or a row of two or three:
    /// large with a few lines under it, or small and a little above the middle.
    private static func quiet(aspects: [Double], page: NormRect, pageSize: SizeInches,
                              gutter: Double) -> [TextTiles.Tile] {
        guard aspects.count <= 3 else { return [] }
        let gap = gutter / max(1, pageSize.aspectRatio), gaps = Double(aspects.count - 1) * gap
        let shape = aspects.reduce(0, +) / pageSize.aspectRatio       // the row's width for its height
        return [(width: page.width, height: 0.62, top: page.y), (width: 0.62, height: 0.48, top: 0.14)].map { room in
            let height = min(room.height, (room.width - gaps) / shape)
            let width = height * shape + gaps
            var x = (1 - width) / 2
            let left = x, y = room.top, under = y + height + gutter * 2
            let boxes = aspects.map { aspect -> NormRect in
                defer { x += height * aspect / pageSize.aspectRatio + gap }
                return NormRect(x: x, y: y, width: height * aspect / pageSize.aspectRatio, height: height)
            }
            // At most ten lines: more would crowd the photo.
            let text = NormRect(x: left, y: under, width: min(width, 5.25 / pageSize.width),
                                height: min(page.maxY - under, 2.4 / pageSize.height))
            return TextTiles.Tile(photos: boxes, text: text)
        }
    }

    /// A chapter's opening page: its title a little down the page, above room
    /// for an intro.
    static func opener(style: BookStyle, pageSize: SizeInches, seed: UInt64) -> LayoutCandidate {
        titled(column(style, pageSize, from: 0.25), boxes: [], style: style, pageHeight: pageSize.height, seed: seed)
    }

    /// The contents page: the title, and the list under it. A short list starts
    /// a little down the page, like a chapter.
    static func contents(style: BookStyle, pageSize: SizeInches, chapters: Int) -> LayoutCandidate {
        titled(column(style, pageSize, from: chapters <= 8 ? 0.25 : 0), boxes: [], style: style, pageHeight: pageSize.height, seed: 0)
    }

    /// A column in the middle of the page, no wider than a line reads well:
    /// about 70 letters.
    private static func column(_ style: BookStyle, _ pageSize: SizeInches, from top: Double) -> NormRect {
        let page = NormRect.full.inset(by: style.pageMargin * 2)
        let width = min(page.width, 5.25 / pageSize.width)
        return NormRect(x: (1 - width) / 2, y: page.y + page.height * top,
                        width: width, height: page.height * (1 - top))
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

    private static func candidate(boxes: [NormRect], _ texts: [(TextRole, NormRect)],
                                  seed: UInt64) -> LayoutCandidate {
        LayoutCandidate(origin: .generated(GeneratedLayoutParams(seed: seed, boxes: boxes)),
                        photoSlotFrames: boxes, textSlotFrames: texts.map(\.1),
                        textRoles: texts.map(\.0))
    }
}
