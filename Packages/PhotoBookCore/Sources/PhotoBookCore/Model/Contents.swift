import Foundation

extension Page {
    /// The chapter this page opens: the title of its text layout.
    public var chapterTitle: String? {
        guard let slot = textSlots.first(where: { $0.isTitle == true }),
              !textSlots.contains(where: { $0.isContents == true }) else { return nil }
        let title = slot.text.string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    /// Makes the title's box as tall as its lines, and moves the text under it
    /// up or down to follow. Leaves boxes the user has moved apart alone.
    public mutating func fitTitle(pageSize: SizeInches) {
        guard !hasUserLockedText, let t = textSlots.firstIndex(where: { $0.isTitle == true }),
              let b = textSlots.firstIndex(where: { $0.isTopAligned == true && $0.isTitle != true }) else { return }
        let title = textSlots[t].frame, body = textSlots[b].frame, gap = body.y - title.maxY
        guard abs(title.x - body.x) < 1e-6, abs(title.width - body.width) < 1e-6, gap > -1e-6, gap < 0.05 else { return }
        guard textSlots[t].text.pointSizeFactor > 0 else { return }
        let height = min(Self.titleHeight(textSlots[t].text, width: title.width, pageSize: pageSize),
                         (body.maxY - title.y) * 0.5)
        textSlots[t].frame.height = height
        textSlots[b].frame.y = title.y + height + gap
        textSlots[b].frame.height = body.maxY - textSlots[b].frame.y
    }

    /// How much of the page's height a title takes, set `width` wide.
    static func titleHeight(_ text: StyledText, width: Double, pageSize: SizeInches) -> Double {
        // Ems in a line. `emWidth` is on the safe side; book faces run narrower.
        let tracking = text.tracking ?? 0
        let room = width * pageSize.aspectRatio / text.pointSizeFactor / 0.87
        var lines = 1.0, used = 0.0
        for word in text.string.split(whereSeparator: \.isWhitespace) {
            let width = emWidth(word) + Double(word.count) * tracking
            if used > 0, used + 0.3 + width > room { lines += 1; used = 0 }
            used += (used > 0 ? 0.3 : 0) + width
        }
        return (lines * 1.15 + (text.isRuled == true ? 0.75 : 0.15)) * text.pointSizeFactor
    }

    /// About how wide a line of text runs: ideographs are square, capitals wide.
    static func emWidth(_ line: Substring) -> Double {
        line.reduce(0) { width, character in
            width + (character.unicodeScalars.first!.value >= 0x2E80 ? 1 : character.isUppercase ? 0.87 : 0.55)
        }
    }
}

extension Book {
    public var hasContents: Bool {
        pages.contains { $0.textSlots.contains { $0.isContents == true } }
    }

    public var hasChapters: Bool { pages.contains { $0.chapterTitle != nil } }

    /// Where an interior page stands in print: 1 is the first left-hand page.
    /// Two-page photos start on the left, so an empty page may come before one.
    private func position(at index: Int) -> Int {
        pages[...index].reduce(0) { count, page in
            page.role != .standard ? count : count + (page.half == .left && !count.isMultiple(of: 2) ? 2 : 1)
        }
    }

    private func pageNumber(at index: Int) -> Int {
        position(at: index) + (style.footer?.firstNumber ?? 1) - 1
    }

    /// Rewrites the contents from the chapters as they are now. Runs after
    /// every edit, so page numbers never go stale. The number leads its line,
    /// padded with digit-wide spaces, so the list lines up without tab stops.
    public mutating func refreshContents() {
        guard hasContents else { return }
        let entries = pages.indices.compactMap { index in
            // A title on the right half of a two-page photo: the photo starts before it.
            pages[index].chapterTitle.map {
                (number: "\(pageNumber(at: pages[index].half == .right && index > 0 ? index - 1 : index))", title: $0)
            }
        }
        let width = entries.map(\.number.count).max() ?? 0
        let text = entries.map {
            String(repeating: "\u{2007}", count: width - $0.number.count) + $0.number + "\u{2003}" + $0.title
        }.joined(separator: "\n")
        for p in pages.indices {
            for s in pages[p].textSlots.indices where pages[p].textSlots[s].isContents == true
                && pages[p].textSlots[s].text.string != text {
                pages[p].textSlots[s].text.string = text
                shrinkToFit(&pages[p].textSlots[s])
            }
        }
    }

    /// Sets a list smaller until all of it fits its box, so no chapter is cut
    /// off. Above body size a line may not wrap either. Never sets it larger.
    /// shortcut: widths are estimated, since this package has no fonts; measure
    /// in the render package if a wide font still overflows (the badge warns).
    private func shrinkToFit(_ slot: inout TextSlot) {
        guard let trim = PresetLibrary.preset(id: presetID)?.trimSize else { return }
        let boxWidth = slot.frame.width * trim.width * 72, boxHeight = slot.frame.height * trim.height * 72
        let widths = slot.text.string.split(separator: "\n").map(Page.emWidth), leading = slot.lineHeight ?? 1.35
        func fits(_ points: Double) -> Bool {
            let lines = widths.map { width -> Double in
                let share = width * points / boxWidth
                // Wrapped lines break between words, so they fill less.
                return share <= 1 ? 1 : (share * 1.1).rounded(.up)
            }
            if points > 12, lines.contains(where: { $0 > 1 }) { return false }
            return lines.reduce(0, +) * points * leading <= boxHeight
        }
        let current = slot.text.pointSizeFactor * trim.height * 72
        var points = current
        while points > 6, !fits(points) { points -= 0.5 }
        if points < current { slot.text.pointSizeFactor = points / (trim.height * 72) }
    }

    /// What the footer calls the part of the book a page is in.
    public func sectionName(at index: Int) -> String? {
        let last = pages[index].half == .left ? min(index + 1, pages.count - 1) : index
        return pages[...last].last { $0.sectionName != nil || $0.chapterTitle != nil }
            .flatMap { $0.sectionName ?? $0.chapterTitle }
    }

    /// A footer across the text's column: number and name at its two ends, the
    /// number on the outside. A tab stands between them; the renderer puts the
    /// dotted line there. Where a photo reaches down into it, the number stays
    /// if there is room, without the name.
    private func footerSlot(_ footer: FooterStyle, at index: Int) -> TextSlot? {
        let page = pages[index], number = pageNumber(at: index), isLeft = !position(at: index).isMultiple(of: 2)
        switch footer.pages {
        case .none: return nil
        case .odd where number.isMultiple(of: 2), .even where !number.isMultiple(of: 2): return nil
        default: break
        }
        let trim = PresetLibrary.preset(id: presetID)?.trimSize ?? SizeInches(width: 8, height: 8)
        let width = min(1 - 2 * max(style.pageMargin, 0.08), 5.25 / trim.width), top = 1 - max(style.pageMargin, 0.05)
        var left = (1 - width) / 2, right = left + width
        let gap = 0.03
        for photo in page.photoSlots.map(\.frame) where photo.maxY > top + 1e-6 && photo.x < right && photo.maxX > left {
            if isLeft { right = max(left, photo.x - gap) } else { left = min(right, photo.maxX + gap) }
        }
        guard right - left > 0.06 else { return nil }
        var name = switch isLeft ? footer.leftName : footer.rightName {
        case .none: ""
        case .bookTitle: title
        case .section: sectionName(at: index) ?? ""
        }
        if right - left < width - 1e-6 { name = "" }
        var text = style.text(.footer, pageHeight: trim.height)
        text.isRuled = footer.isDotted
        return TextSlot(id: page.id, frame: NormRect(x: left, y: top, width: right - left, height: 1 - top),
                        text: StyledText(string: isLeft ? "\(number)\t\(name)" : "\(name)\t\(number)", style: text),
                        role: .footer)
    }

    /// The number printed in the page's bottom margin: the footer the user set
    /// up, or a plain number in a book with a contents page. A photo that
    /// reaches the margin hides its own.
    public func pageNumberSlot(for page: Page) -> TextSlot? {
        if let footer = style.footer, page.role == .standard {
            return pages.firstIndex { $0.id == page.id }.flatMap { footerSlot(footer, at: $0) }
        }
        guard page.role == .standard, style.pageMargin > 0, hasContents,
              let index = pages.firstIndex(where: { $0.id == page.id }) else { return nil }
        // At most 9 print points, less where a small book has a thin margin.
        let trim = PresetLibrary.preset(id: presetID)?.trimSize ?? SizeInches(width: 8, height: 8)
        let factor = min(9 / (trim.height * 72), style.pageMargin * 0.4)
        // The chapter's name follows, except on its own first page.
        var string = "\(pageNumber(at: index))"
        if page.chapterTitle == nil, let chapter = pages[..<index].last(where: { $0.chapterTitle != nil })?.chapterTitle {
            string += "\u{2003}\(chapter)"
        }
        var width = Page.emWidth(string[...]) * factor / trim.aspectRatio
        if width > 0.8 { (string, width) = ("\(pageNumber(at: index))", 0) }
        width = max(0.2, width)
        let top = 1 - style.pageMargin, left = (1 - width) / 2
        let frame = NormRect(x: left, y: top, width: width, height: style.pageMargin)
        guard !page.photoSlots.contains(where: {
            $0.frame.y + $0.frame.height > top + 1e-6 && $0.frame.x < left + width && $0.frame.x + $0.frame.width > left
        }) else { return nil }
        return TextSlot(id: page.id, frame: frame, text: StyledText(
            string: string, fontName: TextRole.fontName,
            pointSizeFactor: factor, alignment: .center))
    }
}
