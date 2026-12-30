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
                           seed: UInt64, texts: Int, room: TextRoom? = nil) -> [LayoutCandidate] {
        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, column(style, pageSize, from: 0))], seed: seed),
                    opener(style: style, pageSize: pageSize, seed: seed)]
        }
        let page = self.page(style, pageSize)
        let tiles = TextTiles.arrangements(aspects: aspects, page: page, pageAspect: pageSize.aspectRatio,
                                           gutter: style.gutter, limit: 10, room: room)
        // The tallest text tiles also come with a title on top.
        let titled = texts > 1 ? tiles : Array(tiles.sorted { $0.text.height > $1.text.height }.prefix(3))
        let quiet = self.quiet(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter, room: room)
            .filter { room?.holds($0.text) ?? true }
            // More text than any of these hold: smaller photos beside or over it.
            + (room != nil && !tiles.contains { room!.holds($0.text) }
                ? column(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter).filter { room!.holds($0.text) }.prefix(2) : [])
        let withTitle = (texts > 1 ? quiet + titled : titled)
            .map { self.titled($0.text, boxes: $0.photos, style: style, pageHeight: pageSize.height, seed: seed) }
        return (quiet + tiles).map { candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed) }
            // Room for a title that isn't written yet comes off the text's.
            + withTitle.filter { texts > 1 || room?.holds($0.textSlotFrames[1]) ?? true }
    }

    /// The page's own photos and text, re-laid as little as it takes to give
    /// the text the room it needs. nil = fine as it is.
    static func refit(photos: [NormRect], text: NormRect, titled hasTitle: Bool, aspects: [Double],
                      pageSize: SizeInches, style: BookStyle, seed: UInt64, room: TextRoom) -> LayoutCandidate? {
        let page = self.page(style, pageSize)
        let quiet = [1, 0.9, 0.8, 0.7, 0.6].flatMap {
            self.quiet(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter, room: room, scale: $0)
        } + column(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter)
        return TextTiles.refit(TextTiles.Tile(photos: photos, text: text), others: quiet, aspects: aspects, page: page,
                               pageAspect: pageSize.aspectRatio, gutter: style.gutter, room: room).map {
            hasTitle ? titled($0.text, boxes: $0.photos, style: style, pageHeight: pageSize.height, seed: seed)
                : candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed)
        }
    }

    /// Pages with text get the wider margins of a book: 8% of the shorter
    /// side, or the book's own if that is more.
    private static func page(_ style: BookStyle, _ pageSize: SizeInches) -> NormRect {
        let margin = max(style.pageMargin, 0.08), aspect = pageSize.aspectRatio
        return NormRect(x: margin / max(1, aspect), y: margin * min(1, aspect),
                        width: 1 - 2 * margin / max(1, aspect), height: 1 - 2 * margin * min(1, aspect))
    }

    /// The way photographers' books show one photo, or a row of two or three:
    /// large with a few lines under it, small and a little above the middle, or
    /// small under the text.
    private static func quiet(aspects: [Double], page: NormRect, pageSize: SizeInches,
                              gutter: Double, room textRoom: TextRoom?, scale: Double = 1) -> [TextTiles.Tile] {
        guard aspects.count <= 3 else { return [] }
        let gap = gutter / max(1, pageSize.aspectRatio), gaps = Double(aspects.count - 1) * gap
        let shape = aspects.reduce(0, +) / pageSize.aspectRatio       // the row's width for its height
        // Or under a column of text, small.
        let column = min(page.width, 5.25 / pageSize.width), small = min(0.28, (column - gaps) / shape) * scale
        var x = (1 - small * shape - gaps) / 2
        let under = aspects.map { aspect -> NormRect in
            let width = small * aspect / pageSize.aspectRatio
            defer { x += width + gap }
            return NormRect(x: x, y: page.maxY - small, width: width, height: small)
        }
        let below = TextTiles.Tile(photos: under, text: NormRect(x: (1 - column) / 2, y: page.y, width: column,
                                                                 height: page.height - small - gutter * 2))
        return [(width: page.width, height: 0.62, top: page.y), (width: 0.62, height: 0.48, top: 0.14)].map { room in
            let height = min(room.height, (room.width - gaps) / shape) * scale
            let width = height * shape + gaps
            var x = (1 - width) / 2
            let left = x, y = room.top, under = y + height + gutter * 2
            let boxes = aspects.map { aspect -> NormRect in
                defer { x += height * aspect / pageSize.aspectRatio + gap }
                return NormRect(x: x, y: y, width: height * aspect / pageSize.aspectRatio, height: height)
            }
            // Ten lines, so the photo stays the subject; more if that's written.
            var text = NormRect(x: left, y: under, width: min(width, 5.25 / pageSize.width),
                                height: min(page.maxY - under, 2.4 / pageSize.height))
            if textRoom?.overflows(text) == true { text.height = page.maxY - under }
            return TextTiles.Tile(photos: boxes, text: text)
        } + [below]
    }

    /// For more text than a masonry holds: one to three photos on top of each
    /// other beside a full column of text, or in a row over it. Largest first.
    private static func column(aspects: [Double], page: NormRect, pageSize: SizeInches,
                               gutter: Double) -> [TextTiles.Tile] {
        guard aspects.count <= 3 else { return [] }
        let ratio = pageSize.aspectRatio, gapX = gutter / max(1, ratio), gapY = gutter * min(1, ratio)
        let count = Double(aspects.count)
        let beside = stride(from: 0.5, through: 0.25, by: -0.05).compactMap { share -> TextTiles.Tile? in
            let width = page.width * share
            var y = page.y
            let boxes = aspects.map { aspect -> NormRect in
                let height = width * ratio / aspect
                defer { y += height + gapY }
                return NormRect(x: page.x, y: y, width: width, height: height)
            }
            guard y - gapY <= page.maxY + 1e-9 else { return nil }
            let left = page.x + width + gapX * 2
            return TextTiles.Tile(photos: boxes, text: NormRect(x: left, y: page.y, width: page.maxX - left, height: page.height))
        }
        let width = min(page.width, 6 / pageSize.width), left = (1 - width) / 2
        let fullHeight = min(page.height * 0.6, (width - (count - 1) * gapX) * ratio / aspects.reduce(0, +))
        let over = stride(from: 1, through: 0.4, by: -0.1).map { scale in
            let height = fullHeight * scale
            var x = left
            let boxes = aspects.map { aspect -> NormRect in
                let width = height * aspect / ratio
                defer { x += width + gapX }
                return NormRect(x: x, y: page.y, width: width, height: height)
            }
            let top = page.y + height + gutter * 2
            return TextTiles.Tile(photos: boxes, text: NormRect(x: left, y: top, width: width, height: page.maxY - top))
        }
        return beside + over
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
