import Foundation
import PhotoBookCore

/// New pages beside an existing one: empty, or taken out of a book design.
extension EditMutations {

    /// Inserts pages before or after a page, or its whole two-page photo when
    /// the page is half of one. Nothing goes before the cover.
    public static func insertPages(_ pages: [Page], spread: Spread? = nil, in book: inout Book,
                                   beside pageID: UUID, before: Bool) {
        guard let page = book.pages.first(where: { $0.id == pageID }), !(before && page.role == .cover) else { return }
        let isBeside = { (other: Page) in other.id == pageID || (page.spreadID != nil && other.spreadID == page.spreadID) }
        guard let index = before ? book.pages.firstIndex(where: isBeside) : book.pages.lastIndex(where: isBeside).map({ $0 + 1 })
        else { return }
        book.pages.insert(contentsOf: pages, at: index)
        if let spread { book.spreads.append(spread) }
    }

    // MARK: Empty pages

    private static let photoPlace = LayoutOrigin.template(id: "photo-place")

    /// Gives an empty page a place for one photo, with a text box if asked for.
    public static func addPhotoPlace(in book: inout Book, pageID: UUID, slotID: UUID, withText: Bool,
                                     engine: BookEngine, preset: PrintPreset) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }), book.pages[index].isBlank else { return }
        book.pages[index].photoSlots = [PhotoSlot(id: slotID, frame: NormRect.full.inset(by: book.style.pageMargin))]
        if withText {
            // Laid out for a square photo until there is one.
            book.pages[index].photoSlots[0].photoID = PhotoID(rawValue: "")
            if let layout = engine.textLayouts(for: pageID, in: book, preset: preset).first {
                applyAlternative(in: &book, candidate: layout, pageID: pageID, pageSize: preset.trimSize)
            }
            book.pages[index].photoSlots[0].id = slotID
            book.pages[index].photoSlots[0].photoID = nil
        }
        book.pages[index].photoSlots[0].isLocked = true
        book.pages[index].origin = photoPlace
    }

    /// Lays a page from `addPhotoPlace` out for the shape of its first photo.
    public static func layOutPhotoPlace(in book: inout Book, slotID: UUID, engine: BookEngine, preset: PrintPreset) {
        guard let page = book.pages.first(where: { $0.origin == photoPlace && $0.photoSlots.map(\.id) == [slotID] && !$0.hasUserLockedText }) else { return }
        let layouts = page.hasTextLayout ? engine.textLayouts(for: page.id, in: book, preset: preset)
            : engine.alternatives(for: page.id, in: book, preset: preset, limit: 1)
        guard let layout = layouts.first(where: { $0.textSlotFrames.count >= page.textSlots.count }) else { return }
        applyAlternative(in: &book, candidate: layout, pageID: page.id, pageSize: preset.trimSize)
    }

    // MARK: Pages of a book design

    /// One page of a design, or both halves of a two-page photo, ready to insert.
    public struct TemplatePage: Identifiable, Equatable, Sendable {
        public var pages: [Page]
        public var spread: Spread?
        public var id: UUID { spread?.id ?? pages[0].id }
    }

    /// The pages of a design with sample text, one of each kind, and the book
    /// to draw them in. Photos the book doesn't use yet go in, each once a
    /// page; other places stay empty.
    public static func templatePages(of template: StarterTemplate, for book: Book, engine: BookEngine, preset: PrintPreset,
                                     contentsTitle: String) -> (book: Book, pages: [TemplatePage]) {
        let unplaced = Set(unplacedPhotoIDs(in: book))
        var sample = engine.showcase(title: book.title, photos: book.photoLibrary.filter { unplaced.contains($0.id) && !$0.isMissing },
                                     preset: preset, template: template, photoOrder: book.style.photoOrder,
                                     contentsTitle: contentsTitle).book
        // The inserted page gets the footer of its new book, not the design's.
        sample.style.footer = nil
        let items = sample.pages.compactMap { page -> TemplatePage? in
            guard page.role == .standard, page.half != .right,
                  !(book.hasContents && page.textSlots.contains { $0.isContents == true }) else { return nil }
            var item = TemplatePage(pages: page.spreadID.map { id in sample.pages.filter { $0.spreadID == id } } ?? [page])
            var used = Set<PhotoID>()
            func once(_ photo: PhotoID?) -> PhotoID? { photo.flatMap { used.insert($0).inserted ? $0 : nil } }
            if let spread = sample.spreads.first(where: { $0.id == page.spreadID }) {
                item.spread = Spread(origin: spread.origin, photoSlots: spread.photoSlots.map {
                    SpreadPhotoSlot(frame: $0.frame, photoID: once($0.photoID), crop: $0.crop)
                })
            }
            let halves = item.spread?.slice()
            for p in item.pages.indices {
                item.pages[p].id = UUID()
                item.pages[p].spreadID = item.spread?.id
                item.pages[p].backgroundColorHex = sample.backgroundHex(of: item.pages[p])
                for t in item.pages[p].textSlots.indices { item.pages[p].textSlots[t].id = UUID() }
                if let halves {
                    item.pages[p].photoSlots = (item.pages[p].half == .left ? halves.left : halves.right).photoSlots
                } else {
                    // Locked, or the next rebuild lays them out like the rest of the book.
                    item.pages[p].photoSlots = item.pages[p].photoSlots.map {
                        PhotoSlot(frame: $0.frame, photoID: once($0.photoID), crop: $0.crop, isLocked: true)
                    }
                }
            }
            return item
        }
        return (sample, items)
    }
}
