import Foundation

/// How much of the page's height a text needs, set `width` (a share of the
/// page) wide, at its own size. The caller measures: this package has no fonts.
public typealias TextHeight = (_ slot: TextSlot, _ width: Double) -> Double

/// How the text on a page fills the room a layout has for it.
final class TextRoom {
    private let height: (Double) -> (text: Double, title: Double), shrinks: Double
    private var heights: [Int: (text: Double, title: Double)] = [:]

    /// `height` = what the text and the title over it need at a width;
    /// `shrinks` = the share of that the text can do with, set smaller.
    init(shrinks: Double, height: @escaping (Double) -> (text: Double, title: Double)) {
        (self.shrinks, self.height) = (shrinks, height)
    }

    private func needed(_ tile: NormRect) -> (text: Double, title: Double) {
        // Many layouts share a width or nearly so: measure in steps of 1%.
        let step = Int(tile.width * 100)
        let needed = heights[step] ?? height(Double(step) / 100)
        heights[step] = needed
        return needed
    }

    /// True when the text fits, at its smallest size if it must.
    func holds(_ tile: NormRect) -> Bool {
        let needed = needed(tile)
        return needed.title + needed.text * shrinks <= tile.height
    }

    /// True when the text fits only at a smaller size, if at all.
    func overflows(_ tile: NormRect) -> Bool {
        let needed = needed(tile)
        return needed.title + needed.text > tile.height
    }

    /// 0 = just right, less = too full or too empty.
    func suits(_ tile: NormRect) -> Double {
        let needed = needed(tile), fill = (needed.title + needed.text) / tile.height
        if !holds(tile) { return -2 - fill }
        // White space counts by its size: a small box may stay half empty.
        return fill > 1 ? 1 - fill : min(0, fill - 0.6) * tile.width * tile.height * 1.5
    }
}

extension Page {
    /// The text that photos and text size follow, if they do.
    private var fittedText: Int? {
        guard fitsText != false, !isLocked else { return nil }
        return textSlots.firstIndex { $0.isBody && !$0.text.string.isEmpty }
    }

    /// True when the page has text that can be fitted: `fitsText` matters.
    public var hasBodyText: Bool { textSlots.contains(where: \.isBody) }

    /// Sets the text 10 to 14 points to fill its box, from 12: smaller when it
    /// is a bit too long, larger when the box is nearly full already.
    public mutating func fitTextSize(pageSize: SizeInches, height: TextHeight) {
        guard let index = fittedText else { return }
        var slot = textSlots[index]
        func fills(_ points: Double) -> Double {
            slot.text.pointSizeFactor = points / (pageSize.height * 72)
            return height(slot, slot.frame.width) / slot.frame.height
        }
        var points = 12.0
        let fill = fills(points)
        if fill > 1 {
            repeat { points -= 0.5 } while points > 10 && fills(points) > 1
        } else if fill >= 0.75 {
            while points < 14, fills(points + 0.5) <= 1 { points += 0.5 }
        }
        textSlots[index].text.pointSizeFactor = points / (pageSize.height * 72)
    }

    /// The room the page's text needs; nil when nothing is written yet.
    /// `keepsBoxes` = an empty title box stays, so its line takes room too.
    func textRoom(pageSize: SizeInches, gutter: Double, keepsBoxes: Bool, height: @escaping TextHeight) -> TextRoom? {
        guard var body = textSlots.first(where: { $0.isBody && !$0.text.string.isEmpty }) else { return nil }
        let title = textSlots.first { $0.isTitle == true && (keepsBoxes || !$0.text.string.isEmpty) }
        if fitsText != false { body.text.pointSizeFactor = 12 / (pageSize.height * 72) }
        // 10 points take (10 / 12)² of the room, and a little for line ends.
        return TextRoom(shrinks: fitsText == false ? 1 : 0.74) { width in
            (height(body, width), title.map { Self.titleHeight($0.text, width: width, pageSize: pageSize) + gutter } ?? 0)
        }
    }
}

extension TextSlot {
    /// The text of a text layout: no title, contents list or caption.
    public var isBody: Bool { isTopAligned == true && isTitle != true && isContents != true }
}

extension BookEngine {
    /// The page re-laid so its photos leave the text the room it needs, close
    /// to how it looks now. nil = nothing to do, or the user has placed or
    /// locked something by hand.
    public func refitLayout(for pageID: UUID, in book: Book, preset: PrintPreset,
                            height: @escaping TextHeight) -> LayoutCandidate? {
        guard let page = book.pages.first(where: { $0.id == pageID }),
              page.role == .standard, page.spreadID == nil, !page.isLocked, page.fitsText != false,
              !page.photoSlots.isEmpty, page.photoSlots.allSatisfy({ $0.photoID != nil && !$0.isLocked }),
              page.textSlots.allSatisfy({ $0.isBody || $0.isTitle == true }),
              let body = page.textSlots.first(where: \.isBody)?.frame,
              page.textSlots.count <= 2,
              let room = page.textRoom(pageSize: preset.trimSize, gutter: book.style.gutter, keepsBoxes: true, height: height)
        else { return nil }
        let title = page.textSlots.first { $0.isTitle == true }?.frame
        let top = title?.y ?? body.y
        let refs = Dictionary(book.photoLibrary.map { ($0.id, $0.aspectRatio) }, uniquingKeysWith: { a, _ in a })
        return TextLayouts.refit(
            photos: page.photoSlots.map(\.frame),
            text: NormRect(x: body.x, y: top, width: body.width, height: body.maxY - top),
            titled: title != nil, aspects: page.photoSlots.map { refs[$0.photoID!] ?? 1 },
            pageSize: preset.trimSize, style: book.style, seed: Self.stableSeed(for: pageID), room: room)
    }
}
