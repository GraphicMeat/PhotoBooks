/// Masonry with one tile of text. Blocks of whole, uncropped photos are cut off
/// the sides of the page one after another, each filling its side exactly; the
/// text takes the rectangle that is left. So all edges are flush, which plain
/// masonry can't promise. Pure and deterministic.
enum TextTiles {
    struct Tile {
        var photos: [NormRect]
        var text: NormRect
    }

    /// The best arrangements, best first, no two of them alike.
    static func arrangements(aspects: [Double], page: NormRect, pageAspect: Double,
                             gutter: Double, limit: Int, room: TextRoom? = nil) -> [Tile] {
        guard !aspects.isEmpty else { return [] }
        // Fill the whole page if that gives a choice. One wide photo can't do
        // that and leave room for text: then fill a band across the middle.
        var found: [(tile: Tile, score: Double)] = [], picked: [Tile] = []
        for share in shares where picked.count < 4 {
            found += search(aspects, page, pageAspect, gutter, share)
                .filter { room?.holds($0.text) ?? true }
                .map { ($0, score($0, page: page, room: room) - (1 - share.w * share.h) * 0.6) }
            picked = pick(from: found, limit: limit)
        }
        return picked
    }

    /// The arrangement most like `current` whose text tile suits the text, or
    /// nil when that is `current` itself.
    static func refit(_ current: Tile, others: [Tile], aspects: [Double], page: NormRect,
                      pageAspect: Double, gutter: Double, room: TextRoom) -> Tile? {
        func score(_ tile: Tile) -> Double {
            // The fit counts most, then the look, then how little changes.
            likeness(tile, kept) + room.suits(tile.text) * 3 + min(1, evenness(tile) * 1.5) * 0.5
                - max(0, tile.text.width / page.width - 0.6) * 2
                // Under 3% of the page a photo is a thumbnail.
                - max(0, 0.03 - tile.photos.map { $0.width * $0.height }.min()!) * 50
        }
        // Text with free page under it takes that first.
        var kept = current
        if room.overflows(current.text) {
            let below = current.photos.filter { $0.y >= current.text.maxY - 1e-6 && $0.x < current.text.maxX && $0.maxX > current.text.x }
            let bottom = below.map { $0.y - gutter * min(1, pageAspect) * 2 }.min() ?? page.maxY
            kept.text.height = max(current.text.height, bottom - current.text.y)
        }
        let same = kept.text == current.text ? nil : kept
        guard room.suits(kept.text) < -0.05 else { return same }
        let found = others + shares.flatMap { search(aspects, page, pageAspect, gutter, $0) }
        guard let best = found.map({ (tile: $0, score: score($0)) }).max(by: { $0.score < $1.score }),
              best.score > score(kept) + 0.2 else { return same }
        return best.tile
    }

    private static let shares: [(w: Double, h: Double)] = [(1, 1), (1, 0.85), (0.85, 1), (1, 0.7), (0.7, 1), (1, 0.55)]

    private static func search(_ aspects: [Double], _ page: NormRect, _ pageAspect: Double,
                               _ gutter: Double, _ share: (w: Double, h: Double)) -> [Tile] {
        let band = NormRect(x: page.x + page.width * (1 - share.w) / 2, y: page.y + page.height * (1 - share.h) / 2,
                            width: page.width * share.w, height: page.height * share.h)
        var search = Search(aspects: aspects, page: page, pageAspect: pageAspect, gutter: gutter)
        search.cut(band, photos: 0..<aspects.count, touching: [],
                   boxes: Array(repeating: band, count: aspects.count))
        return search.found
    }

    /// The best, then whatever scores best among those unlike it, and so on.
    private static func pick(from found: [(tile: Tile, score: Double)], limit: Int) -> [Tile] {
        // No photo much smaller than the others, if there is a way around it.
        let even = found.filter { evenness($0.tile) >= 0.25 }
        var found = even.isEmpty ? found : even, picked: [Tile] = []
        while picked.count < limit, let best = found.max(by: { $0.score < $1.score }) {
            picked.append(best.tile)
            found.removeAll { likeness($0.tile, best.tile) > 0.72 }
        }
        return picked
    }

    /// Photos should be large and near one size; the text a comfortable column.
    private static func score(_ tile: Tile, page: NormRect, room: TextRoom?) -> Double {
        let text = tile.text.width * tile.text.height / (page.width * page.height)
        let column = tile.text.width / page.width
        return min(1, evenness(tile) * 1.5) * 0.5
            + (room?.suits(tile.text) ?? -abs(text - 0.28))
            - max(0, column - 0.5)
    }

    /// The smallest photo's share of the average size: 1 = all the same.
    private static func evenness(_ tile: Tile) -> Double {
        let areas = tile.photos.map { $0.width * $0.height }
        return areas.min()! / (areas.reduce(0, +) / Double(areas.count))
    }

    /// How much two arrangements overlap, box for box: 1 = the same.
    private static func likeness(_ a: Tile, _ b: Tile) -> Double {
        func overlap(_ a: NormRect, _ b: NormRect) -> Double {
            let w = min(a.maxX, b.maxX) - max(a.x, b.x), h = min(a.maxY, b.maxY) - max(a.y, b.y)
            guard w > 0, h > 0 else { return 0 }
            return w * h / (a.width * a.height + b.width * b.height - w * h)
        }
        let photos = zip(a.photos, b.photos).map(overlap).reduce(0, +) / Double(a.photos.count)
        return (photos + overlap(a.text, b.text)) / 2
    }

    private enum Side: CaseIterable { case left, right, top, bottom }

    private struct Search {
        let aspects: [Double], page: NormRect, pageAspect: Double, gutter: Double
        /// `gutter` is a share of the shorter side: the same width both ways.
        var gapX: Double { gutter / max(1, pageAspect) }
        var gapY: Double { gutter * min(1, pageAspect) }
        var found: [Tile] = []

        /// Cuts blocks off `rect` until no photo is left.
        mutating func cut(_ rect: NormRect, photos: Range<Int>, touching: Set<Side>, boxes: [NormRect], depth: Int = 0) {
            // The gap to the text is wider than the gap between photos.
            let text = inset(rect, touching)
            guard text.width >= page.width * 0.26, text.height >= page.height * 0.26 else { return }
            guard !photos.isEmpty else { return found.append(Tile(photos: boxes, text: text)) }
            guard depth < (aspects.count > 8 ? 2 : 3) else { return }
            for count in 1...photos.count {
                for side in Side.allCases {
                    // The extra gap would push the text out of line with a photo
                    // that a later cut puts above, below or beside it.
                    let along: Set<Side> = side == .left || side == .right ? [.left, .right] : [.top, .bottom]
                    // Left and top take the first photos, so the order still reads.
                    let first = side == .left || side == .top
                    let taken = first ? photos.prefix(count) : photos.suffix(count)
                    let rest = first ? photos.dropFirst(count) : photos.dropLast(count)
                    for lines in 1...min(aspects.count > 8 ? 6 : 4, count) {
                        guard let (block, remaining) = block(taken, lines: lines, on: side, of: rect) else { continue }
                        var next = boxes
                        next.replaceSubrange(taken, with: block)
                        cut(remaining, photos: rest, touching: touching.intersection(along).union([side]), boxes: next, depth: depth + 1)
                    }
                }
            }
        }

        private func inset(_ r: NormRect, _ sides: Set<Side>) -> NormRect {
            let left = sides.contains(.left) ? gapX : 0, right = sides.contains(.right) ? gapX : 0
            let top = sides.contains(.top) ? gapY : 0, bottom = sides.contains(.bottom) ? gapY : 0
            return NormRect(x: r.x + left, y: r.y + top, width: r.width - left - right, height: r.height - top - bottom)
        }

        /// Photos in justified lines that fill one whole side of `rect`: rows
        /// for left and right, columns for top and bottom. nil = no room.
        private func block(_ photos: Range<Int>, lines: Int, on side: Side,
                           of rect: NormRect) -> ([NormRect], NormRect)? {
            let isRows = side == .left || side == .right
            let gap = isRows ? gapX : gapY, lineGap = isRows ? gapY : gapX
            // Along the line a photo is `ratio` times as long as the line is thick.
            let ratios = aspects[photos].map { isRows ? $0 / pageAspect : pageAspect / $0 }
            let groups = balanced(ratios, lines: lines)
            // Every line is as long as the block, and together they fill the side.
            let full = isRows ? rect.height : rect.width
            let sums = groups.map { $0.reduce(0, +) }
            let gaps = groups.map { Double($0.count - 1) * gap }
            let length = (full - Double(lines - 1) * lineGap + zip(gaps, sums).map { $0 / $1 }.reduce(0, +))
                / sums.map { 1 / $0 }.reduce(0, +)
            let room = (isRows ? rect.width : rect.height) - length - gap
            guard room > 0 else { return nil }

            let x = side == .right ? rect.maxX - length : rect.x
            let y = side == .bottom ? rect.maxY - length : rect.y
            var boxes: [NormRect] = [], across = 0.0
            for (group, (gaps, sum)) in zip(groups, zip(gaps, sums)) {
                let thickness = (length - gaps) / sum
                var along = 0.0
                for ratio in group {
                    let size = ratio * thickness
                    boxes.append(isRows
                        ? NormRect(x: x + along, y: y + across, width: size, height: thickness)
                        : NormRect(x: x + across, y: y + along, width: thickness, height: size))
                    along += size + gap
                }
                across += thickness + lineGap
            }
            return (boxes, NormRect(
                x: side == .left ? rect.x + length + gapX : rect.x,
                y: side == .top ? rect.y + length + gapY : rect.y,
                width: isRows ? room : rect.width, height: isRows ? rect.height : room))
        }

        /// Splits photos, in order, into lines of about the same length.
        private func balanced(_ ratios: [Double], lines: Int) -> [[Double]] {
            var groups: [[Double]] = [], start = 0
            for line in 0..<lines {
                let left = lines - line - 1
                let target = ratios[start...].reduce(0, +) / Double(left + 1)
                var end = start + 1, sum = ratios[start]
                while end < ratios.count - left, left == 0 || sum + ratios[end] / 2 <= target {
                    sum += ratios[end]
                    end += 1
                }
                groups.append(Array(ratios[start..<end]))
                start = end
            }
            return groups
        }
    }
}
