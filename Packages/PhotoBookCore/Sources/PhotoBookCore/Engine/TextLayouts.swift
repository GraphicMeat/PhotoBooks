/// What a text box in a text layout holds. A body box starts at the top
/// (`TextSlot.isTopAligned`); a title box centers its line like a caption.
public enum TextRole: Sendable, Equatable {
    case title, body

    /// Sizes are print points, so a small book gets readable text too.
    public func style(pageHeight: Double) -> TextStyle {
        switch self {
        case .title: TextStyle(pointSizeFactor: 28 / (pageHeight * 72), alignment: .center)
        case .body: TextStyle(pointSizeFactor: 11 / (pageHeight * 72))
        }
    }
}

/// Page layouts built around text: the text takes one block of the page and
/// the photos pack, whole and uncropped, into the rest. Pure and deterministic.
enum TextLayouts {

    static func candidates(aspects: [Double], pageAspect: Double, style: BookStyle,
                           seed: UInt64) -> [LayoutCandidate] {
        // The gap to the text is wider than the gap between photos.
        let gap = style.gutter * 2
        let page = NormRect.full.inset(by: style.pageMargin)

        guard !aspects.isEmpty else {
            return [candidate(boxes: [], [(.body, textPage(style))], seed: seed),
                    opener(style: style, seed: seed)]
        }
        /// Photos in `area`, pushed to its left (0), middle or right (1), and
        /// the block they really cover, so the text can line up with it.
        func photos(in area: NormRect, x: Double) -> (boxes: [NormRect], block: NormRect) {
            place(pack(aspects, into: area, pageAspect: pageAspect, gutter: style.gutter), in: area, x: x)
        }
        /// Text above or below a block shares its edges, unless the block is
        /// too narrow to read under.
        func column(_ block: NormRect, y: Double, height: Double) -> NormRect {
            block.width < page.width * 0.6
                ? NormRect(x: page.x, y: y, width: page.width, height: height)
                : NormRect(x: block.x, y: y, width: block.width, height: height)
        }

        let (left, right) = split(page, left: 0.5, gap: gap)
        let (top, _) = split(page, top: 0.55, gap: gap)
        let (upper, lower) = split(page, top: 0.3, gap: gap)
        let onLeft = photos(in: left, x: 0), onRight = photos(in: right, x: 1)
        let above = photos(in: top, x: 0.5), below = photos(in: lower, x: 0.5)

        let rightText = onLeft.block.x + onLeft.block.width + gap
        let belowText = above.block.y + above.block.height + gap
        let under = column(above.block, y: belowText, height: page.y + page.height - belowText)
        let (title, intro) = split(under, top: 0.3, gap: 0)
        return [candidate(boxes: onLeft.boxes, [(.body, NormRect(
                    x: rightText, y: page.y, width: page.x + page.width - rightText, height: page.height))], seed: seed),
                candidate(boxes: onRight.boxes, [(.body, NormRect(
                    x: page.x, y: page.y, width: onRight.block.x - gap - page.x, height: page.height))], seed: seed),
                candidate(boxes: above.boxes, [(.body, under)], seed: seed),
                candidate(boxes: below.boxes, [(.body, column(below.block, y: upper.y, height: upper.height))], seed: seed),
                candidate(boxes: above.boxes, [(.title, title), (.body, intro)], seed: seed)]
    }

    /// Moves packed boxes to the top of `area`, at `x` of its spare width.
    private static func place(_ boxes: [NormRect], in area: NormRect,
                              x: Double) -> (boxes: [NormRect], block: NormRect) {
        let minX = boxes.map(\.x).min() ?? area.x, minY = boxes.map(\.y).min() ?? area.y
        let width = (boxes.map { $0.x + $0.width }.max() ?? area.x) - minX
        let height = (boxes.map { $0.y + $0.height }.max() ?? area.y) - minY
        let block = NormRect(x: area.x + (area.width - width) * x, y: area.y, width: width, height: height)
        return (boxes.map {
            NormRect(x: $0.x - minX + block.x, y: $0.y - minY + block.y, width: $0.width, height: $0.height)
        }, block)
    }

    /// A chapter's opening page: its title above room for an intro.
    static func opener(style: BookStyle, seed: UInt64) -> LayoutCandidate {
        let (title, body) = split(textPage(style), top: 0.4, gap: style.gutter * 2)
        return candidate(boxes: [], [(.title, title), (.body, body)], seed: seed)
    }

    /// The contents page: a short title band, and the list in a column under it.
    static func contents(style: BookStyle) -> LayoutCandidate {
        let (title, list) = split(textPage(style), top: 0.2, gap: style.gutter * 2)
        let column = NormRect(x: list.x + list.width * 0.2, y: list.y,
                              width: list.width * 0.6, height: list.height)
        return candidate(boxes: [], [(.title, title), (.body, column)], seed: 0)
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

    /// The masonry or justified arrangement that shows the photos largest.
    private static func pack(_ aspects: [Double], into rect: NormRect,
                             pageAspect: Double, gutter: Double) -> [NormRect] {
        let columns = (1...min(3, aspects.count)).map {
            MasonryLayout.boxes(aspects: aspects, content: rect, pageAspect: pageAspect,
                                gutter: gutter, columns: $0)
        }
        let rows = JustifiedLayout.arrangements(aspects: aspects, content: rect,
                                                pageAspect: pageAspect, gutter: gutter).map(\.boxes)
        func area(_ boxes: [NormRect]) -> Double { boxes.reduce(0) { $0 + $1.width * $1.height } }
        return (columns + rows).max { area($0) < area($1) } ?? []
    }

    private static func split(_ r: NormRect, left share: Double, gap: Double) -> (NormRect, NormRect) {
        let w = (r.width - gap) * share
        return (NormRect(x: r.x, y: r.y, width: w, height: r.height),
                NormRect(x: r.x + w + gap, y: r.y, width: r.width - w - gap, height: r.height))
    }

    private static func split(_ r: NormRect, top share: Double, gap: Double) -> (NormRect, NormRect) {
        let h = (r.height - gap) * share
        return (NormRect(x: r.x, y: r.y, width: r.width, height: h),
                NormRect(x: r.x, y: r.y + h + gap, width: r.width, height: r.height - h - gap))
    }
}
