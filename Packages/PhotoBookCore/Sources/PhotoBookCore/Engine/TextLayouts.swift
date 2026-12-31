/// What a text box in a text layout holds. Both start at the top of their box
/// (`TextSlot.isTopAligned`), level with the photos beside them.
/// `title` names a chapter (heading 1), `heading` is a smaller one.
public enum TextRole: String, Codable, CaseIterable, Sendable {
    case title, heading, body, caption, footer

    /// A book face, on every Mac, iPhone and iPad.
    public static let fontName = "Baskerville"

    /// Sizes are print points, so a small book gets readable text too.
    public func style(pageHeight: Double) -> TextStyle {
        switch self {
        case .title: TextStyle(fontName: Self.fontName, pointSizeFactor: 22 / (pageHeight * 72))
        case .heading: TextStyle(fontName: Self.fontName, pointSizeFactor: 14 / (pageHeight * 72))
        case .body: TextStyle(fontName: Self.fontName, pointSizeFactor: 12 / (pageHeight * 72))
        case .caption: TextStyle(fontName: Self.fontName, pointSizeFactor: 9 / (pageHeight * 72), hasLeadIn: true)
        case .footer: TextStyle(fontName: Self.fontName, pointSizeFactor: 9 / (pageHeight * 72))
        }
    }
}

/// Page layouts built around text: a tile of text in a masonry of whole,
/// uncropped photos, or a page of text alone. Pure and deterministic.
enum TextLayouts {

    /// `texts` = how many texts the page has: two need a title box each time.
    static func candidates(aspects: [Double], pageSize: SizeInches, style: BookStyle,
                           seed: UInt64, texts: Int, room: TextRoom? = nil) -> [LayoutCandidate] {
        let page = self.page(style, pageSize)
        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, column(style, pageSize, from: 0))], seed: seed),
                    opener(style: style, pageSize: pageSize, seed: seed)]
                // Next to a page-filling photo: two notes, and white space.
                + (room != nil ? [] : [candidate(boxes: [], notes(in: page, pageSize: pageSize, from: page.maxY - 1.5 / pageSize.height), seed: seed)])
        }
        let tiles = TextTiles.arrangements(aspects: aspects, page: page, pageAspect: pageSize.aspectRatio,
                                           gutter: style.gutter, limit: 10, room: room)
        // The tallest text tiles also come with a title on top.
        let titled = texts > 1 ? tiles : Array(tiles.sorted { $0.text.height > $1.text.height }.prefix(3))
        let quiet = self.quiet(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter, room: room)
            .filter { room?.holds($0.text) ?? true }
        let column = self.column(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter)
        // More text than any of these hold: smaller photos beside or over it.
        let calm = quiet + (room != nil && !tiles.contains { room!.holds($0.text) } ? column.filter { room!.holds($0.text) }.prefix(4)
            // Many texts need a full column, too.
            : texts > 2 ? column.prefix(4) : [])
        let withTitle = (texts > 1 ? calm + titled : titled)
            .map { self.titled($0.text, boxes: $0.photos, style: style, pageHeight: pageSize.height, seed: seed) }
        return (calm + tiles).map { candidate(boxes: $0.photos, [(.body, $0.text)], seed: seed) }
            // Room for a title that isn't written yet comes off the text's.
            + withTitle.filter { texts > 1 || room?.holds($0.textSlotFrames[1]) ?? true }
            + withNotes(quiet: quiet, page: page, pageSize: pageSize, gutter: style.gutter, room: room, seed: seed)
    }

    /// `layout` for a page with more texts than it has boxes: the box for text
    /// becomes one for each. `letters` = the length of each text, in
    /// the order they go into the boxes; `need` = the page height the text at
    /// that place takes at a width, if it can be measured. On a page without photos the texts
    /// also stand in columns, or step by step to the left and right.
    static func several(_ layout: LayoutCandidate, letters: [Int], pageSize: SizeInches, style: BookStyle,
                        seed: UInt64, need: ((_ text: Int, _ width: Double) -> Double)? = nil) -> [LayoutCandidate] {
        let page = self.page(style, pageSize), aspect = pageSize.aspectRatio
        let leastHeight = 0.42 / pageSize.height
        let gapX = style.gutter * 2 / max(1, aspect), gapY = style.gutter * 2 * min(1, aspect)
        /// Boxes on top of each other, a longer text in a higher one.
        func rows(_ area: NormRect, _ texts: Range<Int>) -> [NormRect] {
            let least = Double(letters[texts].reduce(0, +)) / Double(texts.count) / 2 + 1
            let weights = texts.map { text in
                need.map { max($0(text, area.width), leastHeight) } ?? max(Double(letters[text]), least)
            }
            let height = area.height - gapY * Double(texts.count - 1), all = weights.reduce(0, +)
            var y = area.y
            return weights.map {
                let row = NormRect(x: area.x, y: y, width: area.width, height: height * $0 / all)
                y += row.height + gapY
                return row
            }
        }
        func columns(_ area: NormRect, _ texts: Range<Int>, _ count: Int) -> [NormRect] {
            let width = (area.width - gapX * Double(count - 1)) / Double(count), perColumn = (texts.count + count - 1) / count
            return stride(from: texts.lowerBound, to: texts.upperBound, by: perColumn).enumerated().flatMap { column, first in
                rows(NormRect(x: area.x + Double(column) * (width + gapX), y: area.y, width: width, height: area.height),
                     first..<min(first + perColumn, texts.upperBound))
            }
        }
        guard !layout.textRoles.contains(.caption), let body = layout.textRoles.firstIndex(of: .body) else { return [] }
        let titles = layout.textRoles.count - 1, area = layout.textSlotFrames[body]
        guard letters.count > titles + 1 else { return [] }
        let texts = titles..<letters.count
        var choices = [rows(area, texts)]
        if layout.photoSlotFrames.isEmpty {
            let wide = NormRect(x: page.x, y: area.y, width: page.width, height: page.maxY - area.y)
            choices += [columns(wide, texts, 2), columns(wide, texts, 3)]
            choices.append(rows(wide, texts).enumerated().map { index, row in
                let width = row.width * 0.6
                return NormRect(x: index.isMultiple(of: 2) ? row.x : row.maxX - width, y: row.y, width: width, height: row.height)
            })
            if texts.count == 2 { choices.remove(at: 2) }     // three columns
        }
        return choices.filter { boxes in
            boxes.allSatisfy { $0.width * pageSize.width > 1.4 && $0.height * pageSize.height > 0.4 }
        }.map { boxes in
            // The title starts where the texts under it start.
            let left = boxes.map(\.x).min()!, right = boxes.map(\.maxX).max()!
            let titles = zip(layout.textRoles, layout.textSlotFrames).filter { $0.0 != .body }
                .map { ($0.0, NormRect(x: left, y: $0.1.y, width: right - left, height: $0.1.height)) }
            return candidate(boxes: layout.photoSlotFrames, titles + boxes.map { (.body, $0) }, seed: seed)
        }
    }

    /// A page of text, small photos and notes, closed up around the text as it
    /// is now. nil = too much text for it.
    static func refitNotes(aspects: [Double], pageSize: SizeInches, style: BookStyle, seed: UInt64, room: TextRoom) -> LayoutCandidate? {
        let page = self.page(style, pageSize)
        return withNotes(quiet: quiet(aspects: aspects, page: page, pageSize: pageSize, gutter: style.gutter, room: room),
                         page: page, pageSize: pageSize, gutter: style.gutter, room: room, seed: seed)
            .first { $0.textRoles.first == .body }
    }

    /// Explanations of the photos in two narrow columns: under a large photo,
    /// or at the foot of a page with text and a small photo.
    private static func withNotes(quiet: [TextTiles.Tile], page: NormRect, pageSize: SizeInches, gutter: Double,
                                  room: TextRoom?, seed: UInt64) -> [LayoutCandidate] {
        guard let large = quiet.first, let under = quiet.last, quiet.count > 1 else { return [] }
        let height = 1.1 / pageSize.height, lift = height + gutter * 2
        var text = under.text
        // Up to the photo where there is room below, else shorter.
        let shift = max(0, under.photos[0].maxY + lift - page.maxY)
        text.height -= shift
        var layouts: [LayoutCandidate] = []
        if room == nil {
            layouts.append(candidate(boxes: large.photos, notes(in: page, pageSize: pageSize, from: large.text.y), seed: seed))
        }
        if text.height > 0.08, room?.holds(text) ?? true {
            let photos = under.photos.map { NormRect(x: $0.x, y: $0.y - shift, width: $0.width, height: $0.height) }
            let column = NormRect(x: text.x, y: page.y, width: text.width, height: page.height)
            layouts.append(candidate(boxes: photos, [(.body, text)] + notes(in: column, pageSize: pageSize, from: page.maxY - height),
                                     seed: seed))
        }
        return layouts
    }

    /// Two narrow boxes, left and right of the middle, about ten lines high at most.
    private static func notes(in area: NormRect, pageSize: SizeInches, from top: Double) -> [(TextRole, NormRect)] {
        let width = min(1.8 / pageSize.width, area.width * 0.42), height = min(1.5 / pageSize.height, area.maxY - top)
        return [area.x, area.maxX - width].map { (.caption, NormRect(x: $0, y: top, width: width, height: height)) }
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
        let most = page.height - small - gutter * 2
        let needed = textRoom.map { min(most, max(0.12, $0.height(width: column) * 1.03)) } ?? most
        let under = aspects.map { aspect -> NormRect in
            let width = small * aspect / pageSize.aspectRatio
            defer { x += width + gap }
            return NormRect(x: x, y: page.y + needed + gutter * 2, width: width, height: small)
        }
        let below = TextTiles.Tile(photos: under, text: NormRect(x: (1 - column) / 2, y: page.y, width: column,
                                                                 height: needed))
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
    /// other on either side of a full column of text, or in a row over it.
    /// Largest first.
    private static func column(aspects: [Double], page: NormRect, pageSize: SizeInches,
                               gutter: Double) -> [TextTiles.Tile] {
        guard aspects.count <= 3 else { return [] }
        let ratio = pageSize.aspectRatio, gapX = gutter / max(1, ratio), gapY = gutter * min(1, ratio)
        let count = Double(aspects.count)
        let beside = stride(from: 0.5, through: 0.25, by: -0.05).flatMap { share -> [TextTiles.Tile] in
            let width = page.width * share
            var y = page.y
            let boxes = aspects.map { aspect -> NormRect in
                let height = width * ratio / aspect
                defer { y += height + gapY }
                return NormRect(x: page.x, y: y, width: width, height: height)
            }
            guard y - gapY <= page.maxY + 1e-9 else { return [] }
            let left = page.x + width + gapX * 2
            let text = NormRect(x: left, y: page.y, width: page.maxX - left, height: page.height)
            func mirrored(_ box: NormRect) -> NormRect {
                NormRect(x: 1 - box.maxX, y: box.y, width: box.width, height: box.height)
            }
            return [TextTiles.Tile(photos: boxes, text: text),
                    TextTiles.Tile(photos: boxes.map(mirrored), text: mirrored(text))]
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
        let points = style.text(.title, pageHeight: pageHeight).pointSizeFactor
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
