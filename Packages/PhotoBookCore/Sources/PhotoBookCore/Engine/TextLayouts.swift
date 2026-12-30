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

        func layout(photos: NormRect?, _ texts: [(TextRole, NormRect)]) -> LayoutCandidate {
            let boxes = photos.map {
                pack(aspects, into: $0, pageAspect: pageAspect, gutter: style.gutter)
            } ?? []
            return LayoutCandidate(
                origin: .generated(GeneratedLayoutParams(seed: seed, boxes: boxes)),
                photoSlotFrames: boxes, textSlotFrames: texts.map(\.1), textRoles: texts.map(\.0))
        }

        guard !aspects.isEmpty else {
            let text = NormRect.full.inset(by: style.pageMargin * 2)
            let (title, body) = split(text, top: 0.4, gap: gap)
            return [layout(photos: nil, [(.body, text)]),
                    layout(photos: nil, [(.title, title), (.body, body)])]
        }
        let (left, right) = split(page, left: 0.5, gap: gap)
        let (top, bottom) = split(page, top: 0.55, gap: gap)
        let (upper, lower) = split(page, top: 0.4, gap: gap)
        let (title, intro) = split(bottom, top: 0.3, gap: 0)
        return [layout(photos: left, [(.body, right)]),
                layout(photos: right, [(.body, left)]),
                layout(photos: top, [(.body, bottom)]),
                layout(photos: lower, [(.body, upper)]),
                layout(photos: top, [(.title, title), (.body, intro)])]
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
