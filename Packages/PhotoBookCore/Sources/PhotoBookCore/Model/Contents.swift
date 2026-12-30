import Foundation

extension Page {
    /// The chapter this page opens: the title box of an opener layout, which
    /// always comes before its body box.
    public var chapterTitle: String? {
        guard hasTextLayout, let first = textSlots.first, first.isTopAligned != true,
              !textSlots.contains(where: { $0.isContents == true }) else { return nil }
        let title = first.text.string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : title
    }
}

extension Book {
    public var hasContents: Bool {
        pages.contains { $0.textSlots.contains { $0.isContents == true } }
    }

    public var hasChapters: Bool { pages.contains { $0.chapterTitle != nil } }

    /// Interior pages count from 1, like the page list in the editor.
    private func pageNumber(at index: Int) -> Int {
        pages[...index].count { $0.role == .standard }
    }

    /// Rewrites the contents from the chapters as they are now. Runs after
    /// every edit, so page numbers never go stale. The number leads its line,
    /// padded with digit-wide spaces, so the list lines up without tab stops.
    public mutating func refreshContents() {
        guard hasContents else { return }
        let entries = pages.indices.compactMap { index in
            pages[index].chapterTitle.map { (number: "\(pageNumber(at: index))", title: $0) }
        }
        let width = entries.map(\.number.count).max() ?? 0
        let text = entries.map {
            String(repeating: "\u{2007}", count: width - $0.number.count) + $0.number + "\u{2003}" + $0.title
        }.joined(separator: "\n")
        for p in pages.indices {
            for s in pages[p].textSlots.indices where pages[p].textSlots[s].isContents == true {
                pages[p].textSlots[s].text.string = text
            }
        }
    }

    /// The number printed in the page's bottom margin. Only a book with a
    /// contents page has any, and a photo that reaches the margin hides its own.
    public func pageNumberSlot(for page: Page) -> TextSlot? {
        guard page.role == .standard, style.pageMargin > 0, hasContents,
              let index = pages.firstIndex(where: { $0.id == page.id }) else { return nil }
        let top = 1 - style.pageMargin
        let frame = NormRect(x: 0.4, y: top, width: 0.2, height: style.pageMargin)
        guard !page.photoSlots.contains(where: {
            $0.frame.y + $0.frame.height > top + 1e-6 && $0.frame.x < 0.6 && $0.frame.x + $0.frame.width > 0.4
        }) else { return nil }
        // At most 9 print points, less where a small book has a thin margin.
        let height = PresetLibrary.preset(id: presetID)?.trimSize.height ?? 8
        return TextSlot(id: page.id, frame: frame, text: StyledText(
            string: "\(pageNumber(at: index))",
            pointSizeFactor: min(9 / (height * 72), style.pageMargin * 0.4), alignment: .center))
    }
}
