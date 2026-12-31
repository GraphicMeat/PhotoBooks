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

    // MARK: Places for photos

    /// On a page with a place that waits for its first photo.
    private static let photoPlace = LayoutOrigin.template(id: "photo-place")

    /// Makes room on a page for one more photo, with a text box if asked for.
    /// The page is laid out again; one that holds no more photos gets the
    /// place on top.
    public static func addPhotoPlace(in book: inout Book, pageID: UUID, slotID: UUID, withText: Bool,
                                     engine: BookEngine, preset: PrintPreset) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }), book.pages[index].canTakePhotoPlace else { return }
        let old = book.pages[index]
        // Locked, or a rebuild would swallow it.
        book.pages[index].photoSlots.append(PhotoSlot(id: slotID, frame: NormRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4), isLocked: true))
        if withText {
            addTextPlace(in: &book, pageID: pageID, id: UUID(), engine: engine, preset: preset)
        } else {
            layOutAgain(in: &book, pageID: pageID, usesTextLayout: old.hasTextLayout || (old.photoSlots.isEmpty && !old.textSlots.isEmpty),
                        engine: engine, preset: preset) { $0.first }
        }
        book.pages[index].origin = photoPlace
    }

    /// Adds a text box. Photos make room for it; on a page without any, or
    /// where no layout has room, it goes where `addTextSlot` puts it.
    public static func addTextPlace(in book: inout Book, pageID: UUID, id: UUID, engine: BookEngine, preset: PrintPreset) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        if book.pages[index].canTakePhotoPlace, !book.pages[index].photoSlots.isEmpty {
            var draft = book
            // An empty box of a text layout shows "Your text" on screen and prints nothing.
            draft.pages[index].textSlots.append(TextSlot(id: id, frame: .full, text: StyledText(string: "", pointSizeFactor: 0.02)))
            // Below the texts already there, not as a title above them.
            let titles = draft.pages[index].textSlots.count { $0.styleRole == .title }
            if layOutAgain(in: &draft, pageID: pageID, usesTextLayout: true, engine: engine, preset: preset,
                           pick: { layouts in layouts.first { $0.textRoles.count { $0 == .title } == titles } ?? layouts.first }) {
                book = draft
                return
            }
        }
        addTextSlot(in: &book, pageID: pageID, id: id)
    }

    /// Lays a page from `addPhotoPlace` out for the shape of a place's first photo.
    public static func layOutPhotoPlace(in book: inout Book, slotID: UUID, engine: BookEngine, preset: PrintPreset) {
        guard let page = book.pages.first(where: { $0.origin == photoPlace && $0.photoSlots.contains { $0.id == slotID } }) else { return }
        layOutAgain(in: &book, pageID: page.id, usesTextLayout: page.hasTextLayout, engine: engine, preset: preset) { $0.first }
        // Other places still wait.
        if let index = book.pages.firstIndex(where: { $0.id == page.id }), book.pages[index].photoSlots.contains(where: { $0.photoID == nil }) {
            book.pages[index].origin = photoPlace
        }
    }

    /// Gives a page its next layout, with the same photos, places and texts;
    /// after the last one the first comes again. Works with locked photos too,
    /// since it is asked for: only a locked page stays.
    public static func shuffleLayout(in book: inout Book, pageID: UUID, engine: BookEngine, preset: PrintPreset,
                                     height: TextHeight? = nil) {
        guard let page = book.pages.first(where: { $0.id == pageID }), page.canShuffleLayout else { return }
        if let spreadID = page.spreadID {
            let ids = engine.spreadLayoutOptions(for: spreadID, in: book, preset: preset).map(\.id)
            guard !ids.isEmpty else { return }
            let current = ids.firstIndex { .template(id: $0) == page.origin }
            book = engine.applySpreadTemplate(ids[((current ?? -1) + 1) % ids.count], to: spreadID, in: book, preset: preset)
            return
        }
        let usesTextLayout = page.hasTextLayout || page.photoSlots.isEmpty
        let roles = page.textSlots.map { $0.styleRole ?? .body }
        layOutAgain(in: &book, pageID: pageID, usesTextLayout: usesTextLayout, engine: engine, preset: preset, height: height) { layouts in
            // By looks: the page may have a mark instead of its layout's origin,
            // and two layouts of the same photos can come out the same.
            func looksLike(_ a: LayoutCandidate, _ frames: [NormRect], _ roles: [TextRole]) -> Bool {
                a.photoSlotFrames == frames && (!usesTextLayout || a.textRoles == roles)
            }
            // Without text, no thin row of tiny photos on an empty page.
            func area(_ layout: LayoutCandidate) -> Double { layout.photoSlotFrames.reduce(0) { $0 + $1.width * $1.height } }
            let largest = layouts.map(area).max() ?? 0
            let distinct = layouts.filter { usesTextLayout || area($0) >= largest * 0.4 }.reduce(into: [LayoutCandidate]()) { result, layout in
                if !result.contains(where: { looksLike($0, layout.photoSlotFrames, layout.textRoles) }) { result.append(layout) }
            }
            let current = distinct.firstIndex { looksLike($0, page.photoSlots.map(\.frame), roles) }
            return distinct.isEmpty ? nil : distinct[((current ?? -1) + 1) % distinct.count]
        }
    }

    /// Applies the layout `pick` chooses. Empty places count as square photos
    /// and stay, and so do text boxes placed by hand, unless the layout is one for text.
    @discardableResult
    private static func layOutAgain(in book: inout Book, pageID: UUID, usesTextLayout: Bool, engine: BookEngine, preset: PrintPreset,
                                    height: TextHeight? = nil, pick: ([LayoutCandidate]) -> LayoutCandidate?) -> Bool {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }),
              !(usesTextLayout && book.pages[index].hasUserLockedText) else { return false }
        var draft = book, places: [PhotoID: UUID] = [:]
        for s in draft.pages[index].photoSlots.indices where draft.pages[index].photoSlots[s].photoID == nil {
            let standIn = PhotoID(rawValue: "place-\(draft.pages[index].photoSlots[s].id)")
            places[standIn] = draft.pages[index].photoSlots[s].id
            draft.pages[index].photoSlots[s].photoID = standIn
            draft.photoLibrary.append(PhotoRef(id: standIn, source: .file(bookmark: Data()), pixelWidth: 1000, pixelHeight: 1000))
        }
        let texts = draft.pages[index].textSlots
        let keepsTexts = !usesTextLayout && texts.contains { $0.isLocked }
        if keepsTexts { draft.pages[index].textSlots = [] }
        // Empty boxes count as texts too, or the engine makes no room for them.
        var boxes: [String: UUID] = [:]
        if usesTextLayout {
            for t in draft.pages[index].textSlots.indices where draft.pages[index].textSlots[t].text.string.isEmpty && draft.pages[index].textSlots[t].isContents != true {
                let slotID = draft.pages[index].textSlots[t].id
                boxes[slotID.uuidString] = slotID
                draft.pages[index].textSlots[t].text.string = slotID.uuidString
            }
        }
        var layouts = (usesTextLayout ? engine.textLayouts(for: pageID, in: draft, preset: preset, height: height)
            : engine.alternatives(for: pageID, in: draft, preset: preset, limit: 8))
            .filter { $0.photoSlotFrames.count == draft.pages[index].photoSlots.count
                && $0.textSlotFrames.count >= draft.pages[index].textSlots.count }
        // No boxes nobody asked for, where there is a choice.
        let exact = layouts.filter { $0.textSlotFrames.count == draft.pages[index].textSlots.count }
        if usesTextLayout, !exact.isEmpty { layouts = exact }
        guard let layout = pick(layouts) else { return false }
        applyAlternative(in: &draft, candidate: layout, pageID: pageID, pageSize: preset.trimSize)
        if keepsTexts { draft.pages[index].textSlots = texts }
        for s in draft.pages[index].photoSlots.indices {
            guard let photo = draft.pages[index].photoSlots[s].photoID, let slotID = places[photo] else { continue }
            draft.pages[index].photoSlots[s].id = slotID
            draft.pages[index].photoSlots[s].photoID = nil
            draft.pages[index].photoSlots[s].crop = .full
        }
        for t in draft.pages[index].textSlots.indices {
            guard let slotID = boxes[draft.pages[index].textSlots[t].text.string] else { continue }
            draft.pages[index].textSlots[t].id = slotID
            draft.pages[index].textSlots[t].text.string = ""
        }
        book.pages[index] = draft.pages[index]
        return true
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

extension Page {
    /// Interior pages take another photo; a two-page photo has its own layouts.
    public var canTakePhotoPlace: Bool { role == .standard && spreadID == nil && !isLocked }

    /// Something to lay out, and no lock on the page. A locked text stays
    /// put, so a layout that gives texts their place is out.
    public var canShuffleLayout: Bool {
        role == .standard && !isLocked && !(photoSlots.isEmpty && textSlots.isEmpty)
            && !(hasUserLockedText && spreadID == nil && (hasTextLayout || photoSlots.isEmpty))
    }
}
