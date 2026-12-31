import Foundation
import PhotoBookCore

/// Pure mutation cores for every v1 edit (D2). Each function transforms a
/// `Book` in place and is the body of a `BookDocument.mutate` closure in
/// `BookEditorModel` — pure and unit-testable without UI or a document.
/// A failed precondition (unknown slot/page ID) leaves the book untouched,
/// which `mutate`'s no-op detection turns into "no undo registered".
public enum EditMutations {

    /// (page address, photoSlotIndex) of a photo slot. Scans every editable
    /// surface — interior pages AND the back cover, which lives outside
    /// `book.pages[]` and was therefore unreachable to every edit (issue #5).
    public static func locatePhotoSlot(_ slotID: UUID, in book: Book) -> (page: PageAddress, slotIndex: Int)? {
        for address in book.pageAddresses {
            if let slotIndex = book.page(at: address)?.photoSlots.firstIndex(where: { $0.id == slotID }) {
                return (address, slotIndex)
            }
        }
        return nil
    }

    /// (page address, textSlotIndex) of a text slot, over the same surfaces.
    public static func locateTextSlot(_ slotID: UUID, in book: Book) -> (page: PageAddress, slotIndex: Int)? {
        for address in book.pageAddresses {
            if let slotIndex = book.page(at: address)?.textSlots.firstIndex(where: { $0.id == slotID }) {
                return (address, slotIndex)
            }
        }
        return nil
    }

    /// Library photos not placed in any photo slot, in stable library order.
    public static func unplacedPhotoIDs(in book: Book) -> [PhotoID] {
        var placed = Set<PhotoID>()
        for address in book.pageAddresses {
            for slot in book.page(at: address)?.photoSlots ?? [] {
                if let photoID = slot.photoID { placed.insert(photoID) }
            }
        }
        return book.photoLibrary.map(\.id).filter { !placed.contains($0) }
    }

    /// Centered aspect-fill crop for whatever photo sits in the slot; `.full`
    /// for an empty slot or a dangling photo ID.
    private static func recomputedCrop(photoID: PhotoID?, frame: NormRect,
                                       in book: Book, pageSize: SizeInches) -> NormRect {
        guard let photoID,
              let ref = book.photoLibrary.first(where: { $0.id == photoID })
        else { return .full }
        return defaultCrop(photoAspect: ref.aspectRatio,
                            slotAspect: trueSlotAspect(of: frame, pageSize: pageSize))
    }

    // MARK: Swap

    /// Exchanges the photos of two slots (same or different pages; one side
    /// may be empty — that moves the photo). Both crops reset to the centered
    /// aspect-fill crop for their new occupant; both slots lock (D12).
    public static func swapPhotos(in book: inout Book, slotA: UUID, slotB: UUID, pageSize: SizeInches) {
        // The two halves of a photo across the fold are one photo.
        guard !book.photoSlotIDs(with: slotA).contains(slotB),
              let a = locatePhotoSlot(slotA, in: book),
              let b = locatePhotoSlot(slotB, in: book) else { return }
        let photoA = book.page(at: a.page)?.photoSlots[a.slotIndex].photoID
        let photoB = book.page(at: b.page)?.photoSlots[b.slotIndex].photoID
        setSlot(in: &book, at: a, photoID: photoB, pageSize: pageSize)
        setSlot(in: &book, at: b, photoID: photoA, pageSize: pageSize)
    }

    private static func setSlot(in book: inout Book, at location: (page: PageAddress, slotIndex: Int),
                                photoID: PhotoID?, pageSize: SizeInches) {
        guard var slot = book.page(at: location.page)?.photoSlots[location.slotIndex] else { return }
        // Layout changes read the photos from the spread.
        if let photo = book.spreadPhoto(ofSlot: slot.id) {
            book.setSpreadPhoto(photoID, spread: photo.spread, slot: photo.slot, pageSize: pageSize)
            if showSpreadPhoto(in: &book, slotID: slot.id, isLocked: photoID != nil) { return }
        }
        slot.photoID = photoID
        slot.crop = recomputedCrop(photoID: photoID, frame: slot.frame, in: book, pageSize: pageSize)
        slot.isLocked = (photoID != nil)
        book.updatePage(at: location.page) { $0.photoSlots[location.slotIndex] = slot }
    }

    /// Draws a photo across the fold on both its pages again, from its spread.
    /// `false` for any other photo.
    private static func showSpreadPhoto(in book: inout Book, slotID: UUID, isLocked: Bool) -> Bool {
        guard let photo = book.spreadPhoto(ofSlot: slotID), photo.pageSlotIDs.count == 2 else { return false }
        let halves = book.spreads[photo.spread].slice()
        for var half in halves.left.photoSlots + halves.right.photoSlots where photo.pageSlotIDs.contains(half.id) {
            guard let location = locatePhotoSlot(half.id, in: book) else { continue }
            half.isLocked = isLocked
            book.updatePage(at: location.page) { $0.photoSlots[location.slotIndex] = half }
        }
        return true
    }

    // MARK: Tray assign / remove

    /// Puts a library photo into a slot (empty or occupied — a replaced photo
    /// simply becomes unplaced). Crop recomputes; the slot locks.
    public static func assignPhoto(in book: inout Book, photoID: PhotoID, toSlot slotID: UUID,
                                   pageSize: SizeInches) {
        guard book.photoLibrary.contains(where: { $0.id == photoID }),
              let location = locatePhotoSlot(slotID, in: book) else { return }
        setSlot(in: &book, at: location, photoID: photoID, pageSize: pageSize)
    }

    /// Empties a slot back to the tray. The slot stays (frame untouched),
    /// its lock clears, crop resets — the engine may fill it again.
    public static func removePhoto(in book: inout Book, fromSlot slotID: UUID) {
        guard let location = locatePhotoSlot(slotID, in: book),
              var slot = book.page(at: location.page)?.photoSlots[location.slotIndex],
              slot.photoID != nil else { return }
        if let photo = book.spreadPhoto(ofSlot: slotID) {
            book.spreads[photo.spread].photoSlots[photo.slot].photoID = nil
            book.spreads[photo.spread].photoSlots[photo.slot].crop = .full
            if showSpreadPhoto(in: &book, slotID: slotID, isLocked: false) { return }
        }
        slot.photoID = nil
        slot.crop = .full
        slot.isLocked = false
        book.updatePage(at: location.page) { $0.photoSlots[location.slotIndex] = slot }
    }

    /// Takes a photo off its page without leaving a hole that would print as a
    /// gray box. The photo goes back to the tray.
    /// - The other photos on the page fill the space when nothing is locked.
    /// - With a lock on the page or on a neighbor, only this frame goes away and
    ///   everything else stays where the user put it.
    /// - Covers, spreads and a page's only photo have a fixed frame, so it stays
    ///   empty, ready for another photo.
    public static func removePhotoClosingGap(in book: inout Book, fromSlot slotID: UUID,
                                             engine: BookEngine, preset: PrintPreset) {
        guard let location = locatePhotoSlot(slotID, in: book),
              let page = book.page(at: location.page),
              page.photoSlots[location.slotIndex].photoID != nil else { return }

        removePhoto(in: &book, fromSlot: slotID)
        guard page.spreadID == nil else { return }
        let others = page.photoSlots.filter { $0.id != slotID }
        guard page.role == .standard, others.contains(where: { $0.photoID != nil }) else { return }

        let nothingLocked = !page.isLocked
            && others.allSatisfy { !$0.isLocked } && page.textSlots.allSatisfy { !$0.isLocked }
        if nothingLocked,
           let layout = engine.alternatives(for: page.id, in: book, preset: preset, limit: 1).first,
           layout.textSlotFrames.count >= page.textSlots.count {
            applyAlternative(in: &book, candidate: layout, pageID: page.id, pageSize: preset.trimSize)
        } else {
            book.updatePage(at: location.page) { $0.photoSlots.removeAll { $0.id == slotID } }
        }
    }

    // MARK: Crop / text commits

    /// Commits a crop editor result; the slot locks (manual edit). For a photo
    /// across the fold it is the crop of the whole photo.
    public static func setCrop(in book: inout Book, slotID: UUID, crop: NormRect) {
        guard let location = locatePhotoSlot(slotID, in: book) else { return }
        if let photo = book.spreadPhoto(ofSlot: slotID) {
            book.spreads[photo.spread].photoSlots[photo.slot].crop = crop
            if showSpreadPhoto(in: &book, slotID: slotID, isLocked: true) { return }
        }
        book.updatePage(at: location.page) {
            $0.photoSlots[location.slotIndex].crop = crop
            $0.photoSlots[location.slotIndex].isLocked = true
        }
    }

    /// Commits a manual move/resize; the slot locks so the engine leaves it put.
    /// Half of a photo across the fold stays: alone it would tear the photo.
    public static func setFrame(in book: inout Book, slotID: UUID, frame: NormRect) {
        guard book.photoSlotIDs(with: slotID).count == 1,
              let location = locatePhotoSlot(slotID, in: book) else { return }
        book.updatePage(at: location.page) {
            $0.photoSlots[location.slotIndex].frame = frame
            $0.photoSlots[location.slotIndex].isLocked = true
        }
    }

    /// Commits a text editor result; the slot locks (manual edit).
    public static func setText(in book: inout Book, slotID: UUID, text: StyledText) {
        guard let location = locateEditableTextSlot(slotID, in: book) else { return }
        let pageSize = PresetLibrary.preset(id: book.presetID)?.trimSize
        book.updatePage(at: location.page) {
            let old = $0.textSlots[location.slotIndex]
            // A size the user picks stays.
            if old.isBody, abs(old.text.pointSizeFactor - text.pointSizeFactor) > 1e-6 { $0.fitsText = false }
            $0.textSlots[location.slotIndex].text = text
            $0.textSlots[location.slotIndex].isLocked = true
            if $0.textSlots[location.slotIndex].isTitle == true, let pageSize { $0.fitTitle(pageSize: pageSize) }
        }
    }

    // MARK: Fitting photos and text to each other

    /// Moves the page's photos to give its text the room it needs, then sets
    /// the text's size to fill it. Slots keep their ids, so the selection
    /// stays. `movesPhotos` = false right after the user picked a layout.
    public static func fitText(in book: inout Book, pageID: UUID, engine: BookEngine, preset: PrintPreset,
                               movesPhotos: Bool = true, height: @escaping TextHeight) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        var page = book.pages[index]
        if movesPhotos, let layout = engine.refitLayout(for: pageID, in: book, preset: preset, height: height) {
            for (i, frame) in layout.photoSlotFrames.enumerated() {
                page.photoSlots[i].frame = frame
                page.photoSlots[i].crop = recomputedCrop(photoID: page.photoSlots[i].photoID, frame: frame,
                                                         in: book, pageSize: preset.trimSize)
            }
            for (role, frame) in zip(layout.textRoles, layout.textSlotFrames) where role != .caption {
                let slot = page.textSlots.firstIndex { $0.styleRole == role }
                if let slot { page.textSlots[slot].frame = frame }
            }
            page.origin = layout.origin
            page.fitTitle(pageSize: preset.trimSize)
        }
        page.fitTextSize(pageSize: preset.trimSize, style: book.style, height: height)
        book.pages[index] = page
    }

    /// Whether photos and text size follow the text on a page.
    public static func setFitsText(in book: inout Book, pageID: UUID, _ fits: Bool) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        book.pages[index].fitsText = fits ? nil : false
    }

    // MARK: Text slot lifecycle (freeform placement)

    /// Adds a default, pinned text box to a page (interior pages only — the
    /// caller gates on role). `isLocked = true`: user text is a freeform
    /// overlay the engine never moves or deletes. The `id` is supplied by the
    /// caller so it can select + open the editor on the new box.
    public static func addTextSlot(in book: inout Book, pageID: UUID, id: UUID = UUID()) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        // Where no text is yet; on a full page a little off the others.
        let places = [0.42, 0.60, 0.78, 0.24, 0.06].map { NormRect(x: 0.25, y: $0, width: 0.50, height: 0.16) }
        var frame = places.first { place in
            !book.pages[index].textSlots.map(\.frame).contains {
                $0.x < place.maxX && place.x < $0.maxX && $0.y < place.maxY - 1e-9 && place.y < $0.maxY - 1e-9
            }
        } ?? places[0]
        while frame.maxY < 0.95, book.pages[index].textSlots.contains(where: { abs($0.frame.x - frame.x) + abs($0.frame.y - frame.y) < 0.02 }) {
            frame.x += 0.03
            frame.y += 0.06
        }
        let slot = TextSlot(
            id: id,
            frame: frame,
            text: StyledText(string: "Text", fontName: "",
                             pointSizeFactor: 0.05,
                             colorHex: BookStyle.contrastingColorHex(on: book.backgroundHex(of: book.pages[index])),
                             alignment: .center),
            isLocked: true)
        book.pages[index].textSlots.append(slot)
    }

    /// Commits a manual text-box move/resize; keeps the slot locked so the
    /// engine leaves it put (mirror of `setFrame` for photo slots).
    public static func setTextFrame(in book: inout Book, slotID: UUID, frame: NormRect) {
        guard let location = locateEditableTextSlot(slotID, in: book) else { return }
        book.updatePage(at: location.page) {
            $0.textSlots[location.slotIndex].frame = frame
            $0.textSlots[location.slotIndex].isLocked = true
            if $0.textSlots[location.slotIndex].isTopAligned == true { $0.fitsText = false }
        }
    }

    /// Deletes a text box from its page.
    public static func removeTextSlot(in book: inout Book, slotID: UUID) {
        guard let location = locateEditableTextSlot(slotID, in: book) else { return }
        book.updatePage(at: location.page) { $0.textSlots.remove(at: location.slotIndex) }
    }

    // MARK: Page lock

    public static func togglePageLock(in book: inout Book, pageID: UUID) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        book.pages[index].isLocked.toggle()
    }

    /// Manually toggles a photo slot's lock. Unlocking returns the slot's
    /// content to the engine's pool (spec lock model: lock state visible,
    /// undoable, and reversible).
    public static func togglePhotoSlotLock(in book: inout Book, slotID: UUID) {
        guard let location = locatePhotoSlot(slotID, in: book),
              let slot = book.page(at: location.page)?.photoSlots[location.slotIndex] else { return }
        setPhotoSlotLock(in: &book, slotID: slotID, isLocked: !slot.isLocked)
    }

    /// Sets a photo slot's lock outright (the "return this photo to automatic
    /// layout" path needs an unlock, not a toggle).
    public static func setPhotoSlotLock(in book: inout Book, slotID: UUID, isLocked: Bool) {
        for id in book.photoSlotIDs(with: slotID) {
            guard let location = locatePhotoSlot(id, in: book) else { continue }
            book.updatePage(at: location.page) { $0.photoSlots[location.slotIndex].isLocked = isLocked }
        }
    }

    /// The user's lock on a text box: until it is off again, nothing about
    /// the box can be changed.
    public static func toggleTextSlotLock(in book: inout Book, slotID: UUID) {
        guard let location = locateTextSlot(slotID, in: book) else { return }
        book.updatePage(at: location.page) {
            let isLocked = $0.textSlots[location.slotIndex].isUserLocked == true
            $0.textSlots[location.slotIndex].isUserLocked = isLocked ? nil : true
            $0.textSlots[location.slotIndex].isLocked = true
        }
    }

    private static func locateEditableTextSlot(_ slotID: UUID, in book: Book) -> (page: PageAddress, slotIndex: Int)? {
        locateTextSlot(slotID, in: book).flatMap {
            book.page(at: $0.page)?.textSlots[$0.slotIndex].isUserLocked == true ? nil : $0
        }
    }

    /// Pages a `.book`-scope reshuffle leaves untouched: the cover (the
    /// engine relayouts standard pages only) plus every page frozen by the
    /// conservative lock policy (Plan 2: a page is reshuffleable only when
    /// neither it nor any of its slots is locked). `changePreset` flags
    /// exactly these pages for review on a cross-class switch — their
    /// frames were designed for the old aspect class.
    public static func reshuffleFrozenPageIDs(in book: Book) -> Set<UUID> {
        Set(book.pages.filter { page in
            page.role == .cover
                || page.isLocked
                || page.photoSlots.contains(where: \.isLocked)
                || page.textSlots.contains(where: \.isLocked)
        }.map(\.id))
    }

    // MARK: Template switch

    /// Applies an engine `LayoutCandidate` to a page: photos flow into the
    /// new frames in slot order (extra photos drop to the tray, missing ones
    /// leave empty slots), crops recompute, slot locks carry over BY SLOT ORDER
    /// (photos in the order they appear in photoSlots), text content carries
    /// over in order, and the page records the candidate's origin (D9).
    public static func applyAlternative(in book: inout Book, candidate: LayoutCandidate,
                                        pageID: UUID, pageSize: SizeInches) {
        guard let pageIndex = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        var page = book.pages[pageIndex]

        let placements = page.photoSlots.compactMap { slot in
            slot.photoID.map { (photoID: $0, wasLocked: slot.isLocked) }
        }
        var newPhotoSlots: [PhotoSlot] = []
        for (index, frame) in candidate.photoSlotFrames.enumerated() {
            if index < placements.count {
                let placement = placements[index]
                newPhotoSlots.append(PhotoSlot(
                    frame: frame,
                    photoID: placement.photoID,
                    crop: recomputedCrop(photoID: placement.photoID, frame: frame,
                                         in: book, pageSize: pageSize),
                    isLocked: placement.wasLocked))
            } else {
                newPhotoSlots.append(PhotoSlot(frame: frame))
            }
        }

        let oldTexts = page.textSlots
        var newTextSlots = textLayoutSlots(candidate, texts: oldTexts, style: book.style, pageHeight: pageSize.height)
        for (index, frame) in candidate.textSlotFrames.enumerated() where candidate.textRoles.isEmpty {
            if index < oldTexts.count {
                newTextSlots.append(TextSlot(frame: frame, text: oldTexts[index].text,
                                             isLocked: oldTexts[index].isLocked))
            } else {
                // Same empty-text defaults the engine uses for fresh zones.
                newTextSlots.append(TextSlot(frame: frame,
                                             text: StyledText(string: "", fontName: "",
                                                              pointSizeFactor: 0.04,
                                                              colorHex: BookStyle.contrastingColorHex(on: book.backgroundHex(of: page)),
                                                              alignment: .center)))
            }
        }

        page.photoSlots = newPhotoSlots
        if !page.hasUserLockedText { page.textSlots = newTextSlots }
        page.fitTitle(pageSize: pageSize)
        page.origin = candidate.origin
        book.pages[pageIndex] = page
    }

    /// The text boxes of a text layout, one per role; empty for a caption
    /// layout. Written text goes to a box of its own role first, then to
    /// whatever box is left, where it takes that box's style. Boxes are locked:
    /// the engine must never re-lay or drop what the user writes there.
    private static func textLayoutSlots(_ candidate: LayoutCandidate, texts: [TextSlot],
                                        style: BookStyle, pageHeight: Double) -> [TextSlot] {
        var written = texts.filter { !$0.text.string.isEmpty }
        var slots = zip(candidate.textRoles, candidate.textSlotFrames).map { role, frame in
            // The contents list takes the body's box.
            let old = written.firstIndex { $0.styleRole == role || (role == .body && $0.isContents == true) }
                .map { written.remove(at: $0) }
            return TextSlot(frame: frame,
                            text: old?.text ?? StyledText(string: "", style: style.text(role, pageHeight: pageHeight)),
                            isLocked: true, isTopAligned: true,
                            isContents: old?.isContents, isTitle: role == .title ? true : nil,
                            role: role == .caption ? .caption : nil)
        }
        for index in slots.indices where slots[index].text.string.isEmpty && !written.isEmpty {
            let next = slots[index].isTitle == true ? written.titleIndex ?? 0 : 0
            let text = written.remove(at: next).text
            slots[index].text.string = text.string
            slots[index].text.spans = text.spans
        }
        return slots
    }

    // MARK: Text pages

    /// Inserts a page of text after `pageID` (after the whole spread when that
    /// page is half of one).
    public static func addTextPage(in book: inout Book, after pageID: UUID, id: UUID,
                                   engine: BookEngine, preset: PrintPreset) {
        insertPages([Page(id: id, origin: .template(id: "blank"))], in: &book, beside: pageID, before: false)
        if let layout = engine.textLayouts(for: id, in: book, preset: preset).first {
            applyAlternative(in: &book, candidate: layout, pageID: id, pageSize: preset.trimSize)
        }
    }

    /// Cuts text that is too long for its page and carries it on over as many
    /// new text pages as it takes, in the same style. `fits` = how many UTF-16
    /// units of a slot's text its box holds.
    public static func continueText(in book: inout Book, pageID: UUID, engine: BookEngine,
                                    preset: PrintPreset, fits: (TextSlot) -> Int) {
        guard let p = book.pages.firstIndex(where: { $0.id == pageID }),
              let s = book.pages[p].textSlots.firstIndex(where: \.isBody) else { return }
        // Text set small to squeeze it in goes back to its normal size.
        if book.pages[p].fitsText != false {
            book.pages[p].textSlots[s].text.pointSizeFactor = book.style.text(.body, pageHeight: preset.trimSize.height).pointSizeFactor
        }
        var last = pageID, slot = book.pages[p].textSlots[s]
        while true {
            let text = slot.text.string as NSString
            var count = fits(slot)
            guard count > 0, count < text.length else { return }
            count = pageBreak(in: slot, count: count, fits: fits)
            let head = text.substring(to: count), rest = text.substring(from: count)
            book.updateTextSlot(slot.id) { $0.text.string = head.trimmingCharacters(in: .whitespacesAndNewlines) }
            let id = UUID()
            addTextPage(in: &book, after: last, id: id, engine: engine, preset: preset)
            guard var next = book.pages.first(where: { $0.id == id })?.textSlots.first else { return }
            next.text = slot.text
            next.text.string = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            book.updateTextSlot(next.id) { $0 = next }
            (last, slot) = (id, next)
        }
    }

    /// Where a page that holds `count` units of a text ends: no page starts or
    /// ends with only a few words of a paragraph. Moving a line on means
    /// measuring a box one line lower, so the page still ends with a full line.
    private static func pageBreak(in slot: TextSlot, count: Int, fits: (TextSlot) -> Int) -> Int {
        let text = slot.text.string as NSString, line = (slot.lineHeight ?? 1.4) * slot.text.pointSizeFactor
        let paragraph = text.paragraphRange(for: NSRange(location: count, length: 0))
        guard count > paragraph.location else { return count }
        var end = count
        for lines in 0...2 {
            var shorter = slot
            shorter.frame.height -= Double(lines) * line
            end = lines == 0 ? count : fits(shorter)
            // Two lines are 140 letters or so; two lines moved on are enough.
            if NSMaxRange(paragraph) - end >= 140 || lines == 2 { break }
        }
        if end - paragraph.location >= 70 { return end }
        // Too short to share out: all of it goes to the next page.
        return paragraph.location > 0 ? paragraph.location : count
    }

    /// Puts a chapter's title in a white framed box on a page of photos, on the
    /// right-hand page when they run across two.
    public static func addChapterTitle(in book: inout Book, pageID: UUID, id: UUID, title: String) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        let page = book.pages[index].spreadID
            .flatMap { spread in book.pages.firstIndex { $0.spreadID == spread && $0.half == .right } } ?? index
        var text = StyledText(string: title, style: book.style.text(.title, pageHeight: pageHeight(of: book)))
        text.alignment = .center
        book.pages[page].textSlots.append(TextSlot(
            id: id, frame: NormRect(x: 0.18, y: 0.38, width: 0.64, height: 0.24),
            text: text,
            isLocked: true, isTitle: true, isBoxed: true))
    }

    // MARK: Text styles of the whole book

    private static func pageHeight(of book: Book) -> Double {
        PresetLibrary.preset(id: book.presetID)?.trimSize.height ?? 8
    }

    /// Changes one of the book's text styles, and all text set in it. What the
    /// user has set differently on a single box stays. The contents list goes
    /// with the body text, but keeps its size.
    public static func setTextStyle(in book: inout Book, role: TextRole, _ style: TextStyle) {
        let old = book.style.text(role, pageHeight: pageHeight(of: book))
        guard style != old else { return }
        var styles = book.style.textStyles ?? [:]
        styles[role.rawValue] = style
        book.style.textStyles = styles
        func restyled(_ text: StyledText, size: Bool, fits: Bool) -> StyledText {
            var text = text
            func follow<Value: Equatable>(_ path: WritableKeyPath<TextStyle, Value>) {
                if text.style[keyPath: path] == old[keyPath: path] { text.style[keyPath: path] = style[keyPath: path] }
            }
            follow(\.fontName)
            follow(\.colorHex)
            follow(\.alignment)
            follow(\.tracking)
            follow(\.isRuled)
            follow(\.hasLeadIn)
            follow(\.hasDropCap)
            follow(\.formatting.isBold)
            follow(\.formatting.isItalic)
            follow(\.formatting.isUnderlined)
            follow(\.formatting.isStruckThrough)
            follow(\.formatting.lineSpacing)
            follow(\.formatting.spaceBefore)
            follow(\.formatting.spaceAfter)
            follow(\.formatting.indent)
            follow(\.formatting.list)
            if fits { text.pointSizeFactor = style.pointSizeFactor }
            else if size, abs(text.pointSizeFactor - old.pointSizeFactor) < 1e-6 { text.pointSizeFactor = style.pointSizeFactor }
            return text
        }
        for p in book.pages.indices {
            for s in book.pages[p].textSlots.indices {
                let slot = book.pages[p].textSlots[s]
                guard slot.styleRole == role || (slot.isContents == true && role == .body) else { continue }
                book.pages[p].textSlots[s].text = restyled(slot.text, size: slot.isContents != true,
                                                           fits: slot.isBody && book.pages[p].fitsText != false)
            }
            if let trim = PresetLibrary.preset(id: book.presetID)?.trimSize { book.pages[p].fitTitle(pageSize: trim) }
        }
    }

    /// Sets a text box in one of the book's styles, which it then follows. A
    /// title also names a chapter.
    public static func setTextRole(in book: inout Book, slotID: UUID, _ role: TextRole) {
        let style = book.style.text(role, pageHeight: pageHeight(of: book))
        book.updateTextSlot(slotID) {
            guard $0.isContents != true, $0.isUserLocked != true else { return }
            $0.isTitle = role == .title ? true : nil
            $0.role = role == .title ? nil : role
            $0.text.style = style
        }
    }

    /// Adds a small explanation of a photo at the foot of a page.
    public static func addNote(in book: inout Book, pageID: UUID, id: UUID, text: String) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }),
              let trim = PresetLibrary.preset(id: book.presetID)?.trimSize else { return }
        let width = min(0.4, 1.8 / trim.width), height = min(0.2, 1.1 / trim.height)
        // Left first, then the free places beside it.
        let taken = book.pages[index].textSlots.count { $0.role == .caption }
        let x = [0.08, 0.92 - width, (1 - width) / 2][taken % 3]
        book.pages[index].textSlots.append(TextSlot(
            id: id, frame: NormRect(x: x, y: 0.92 - height, width: width, height: height),
            text: StyledText(string: text, style: book.style.text(.caption, pageHeight: trim.height)),
            isLocked: true, isTopAligned: true, role: .caption))
    }

    /// What the footer calls this part of the book; empty = the chapter's title.
    public static func setSectionName(in book: inout Book, pageID: UUID, _ name: String) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        book.pages[index].sectionName = name.isEmpty ? nil : name
    }

    /// Puts a white framed box around a text box, or takes it away.
    public static func toggleTextFrame(in book: inout Book, slotID: UUID) {
        book.updateTextSlot(slotID) {
            guard $0.isUserLocked != true else { return }
            $0.isBoxed = $0.isBoxed == true ? nil : true
        }
    }

    /// Deletes an interior page; its photos return to the tray. Covers and
    /// spread halves stay.
    public static func deletePage(in book: inout Book, pageID: UUID) {
        book.pages.removeAll { $0.id == pageID && $0.role == .standard && $0.spreadID == nil }
    }

    // MARK: Page reorder (cover pinned)

    /// Reorders STANDARD pages; the cover (pages[0] when role == .cover)
    /// never moves. Offsets are in standard-page space: offset 0 is the first
    /// page AFTER the cover. Semantics match SwiftUI's
    /// `onMove(fromOffsets:toOffset:)` — `destination` is expressed in
    /// pre-removal indices (parity-tested exhaustively, D7).
    public static func movePages(in book: inout Book, fromStandardOffsets source: IndexSet,
                                 toStandardOffset destination: Int) {
        let coverCount = (book.pages.first?.role == .cover) ? 1 : 0
        let standard = Array(book.pages.dropFirst(coverCount))
        let sortedSource = source.sorted().filter { standard.indices.contains($0) }
        guard !sortedSource.isEmpty, destination >= 0, destination <= standard.count else { return }

        let moved = sortedSource.map { standard[$0] }
        let removedBeforeDestination = sortedSource.filter { $0 < destination }.count
        var remaining = standard
        for index in sortedSource.reversed() { remaining.remove(at: index) }
        remaining.insert(contentsOf: moved, at: destination - removedBeforeDestination)
        book.pages = Array(book.pages.prefix(coverCount)) + remaining
    }

    // MARK: Edge style (D3)

    /// Sets or clears the per-page edge-style override.
    /// Pass `nil` to inherit from the book's style default.
    /// Leaves the book untouched if the pageID is not found.
    public static func setPageEdgeStyle(in book: inout Book, pageID: UUID, override: EdgeStyle?) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        book.pages[index].edgeStyleOverride = override
    }

    /// Sets the book-wide edge-style default in `book.style`.
    public static func setBookEdgeStyle(in book: inout Book, _ style: EdgeStyle) {
        book.style.edgeStyle = style
    }

    // MARK: Background color

    /// Sets or clears the per-page background override (`nil` = inherit book
    /// default). No-op for an unknown page id.
    public static func setPageBackground(in book: inout Book, pageID: UUID, hex: String?) {
        guard let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        book.pages[index].backgroundColorHex = hex
    }

    /// Sets the book-wide default background.
    public static func setBookBackground(in book: inout Book, hex: String) {
        book.style.backgroundColorHex = hex
    }

    // MARK: Missing photos

    /// Marks library refs missing (stale bookmark / deleted asset).
    public static func markMissing(in book: inout Book, photoIDs: Set<PhotoID>) {
        for index in book.photoLibrary.indices
        where photoIDs.contains(book.photoLibrary[index].id) && !book.photoLibrary[index].isMissing {
            book.photoLibrary[index].isMissing = true
        }
    }

    /// Replaces a missing ref's source with a freshly read one, KEEPING the
    /// original `PhotoID` (slots reference the ID; `MetadataReader` derives a
    /// new path-based ID that must not leak into the library — D8).
    public static func relinkPhoto(in book: inout Book, photoID: PhotoID, with fresh: PhotoRef) {
        guard let index = book.photoLibrary.firstIndex(where: { $0.id == photoID }) else { return }
        var updated = fresh
        updated.id = photoID
        updated.isMissing = false
        updated.chapter = book.photoLibrary[index].chapter
        book.photoLibrary[index] = updated
    }

    /// Commits the spine editor: the title (the spine's string) and the style
    /// it prints in. A blank string keeps the old title — a book with no name
    /// has nothing to print — while the restyling still lands.
    public static func setSpineText(in book: inout Book, _ text: StyledText) {
        book.spineStyle = text.style
        let trimmed = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        book.title = trimmed
    }

    /// Renames the book. The title is what the spine prints, so this is the
    /// UI edit behind "the spine text was not editable" (issue #5); it also
    /// drives the window title, PDF metadata and export filenames. Blank input
    /// is ignored — a book with no name has nothing to print on the spine.
    public static func setBookTitle(in book: inout Book, _ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        book.title = trimmed
    }

    /// Removes a photo from the book entirely: every slot referencing it is
    /// emptied (crop reset, lock cleared — the engine may refill them) and
    /// the library ref is dropped. The PhotoKit-deleted path: relinking is
    /// impossible, so the user removes instead (D8).
    public static func removePhotoFromBook(in book: inout Book, photoID: PhotoID) {
        guard book.photoLibrary.contains(where: { $0.id == photoID }) else { return }
        for address in book.pageAddresses {
            book.updatePage(at: address) { page in
                for slotIndex in page.photoSlots.indices
                where page.photoSlots[slotIndex].photoID == photoID {
                    page.photoSlots[slotIndex].photoID = nil
                    page.photoSlots[slotIndex].crop = .full
                    page.photoSlots[slotIndex].isLocked = false
                }
            }
        }
        for s in book.spreads.indices {
            for i in book.spreads[s].photoSlots.indices where book.spreads[s].photoSlots[i].photoID == photoID {
                book.spreads[s].photoSlots[i].photoID = nil
                book.spreads[s].photoSlots[i].crop = .full
            }
        }
        book.photoLibrary.removeAll { $0.id == photoID }
    }
}

private extension Book {
    mutating func updateTextSlot(_ id: UUID, _ body: (inout TextSlot) -> Void) {
        guard let location = EditMutations.locateTextSlot(id, in: self) else { return }
        updatePage(at: location.page) { body(&$0.textSlots[location.slotIndex]) }
    }
}
