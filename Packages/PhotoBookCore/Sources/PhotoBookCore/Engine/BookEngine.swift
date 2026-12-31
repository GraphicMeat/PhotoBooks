import Foundation

public enum ReshuffleScope: Equatable, Sendable {
    case book
    case page(UUID)
}

/// The hybrid layout engine: analyze → sequence → paginate → candidates from
/// every provider → provider-blind scoring → assembled `Book`.
///
/// Determinism: every UUID comes from `DeterministicIDGenerator`, every
/// layout decision from `SplitMix64` — both fed only by the caller's seed.
/// Same inputs + same seed = byte-identical `Book` through
/// `BookSerializer.encode`.
public struct BookEngine: Sendable {

    /// A single photo this wide (pixel aspect ratio) or wider is auto-promoted
    /// to a full 2-page panorama spread during `makeBook`.
    public static let panoramaAspectThreshold = 2.2

    /// A single photo at or above this aspect ratio AND with importance
    /// ≥ `ImportanceWeight.heroThreshold` is auto-promoted to a full 2-page
    /// hero spread during `makeBook` (an ADDITIONAL trigger to the panorama
    /// path, which the panorama branch — checked first — already covers for
    /// aspect ≥ `panoramaAspectThreshold`).
    public static let heroAspectThreshold = 1.2

    /// Minimum number of standard (non-spread) interior pages that must be
    /// emitted after an auto-promoted hero spread before the next hero may be
    /// promoted. The first hero has no spacing requirement.
    public static let heroSpreadMinSpacing = 6

    private let providers: [any LayoutProvider]
    private let scorer: LayoutScorer
    private let spreadTemplates: SpreadTemplateProvider

    public init(providers: [any LayoutProvider], scorer: LayoutScorer) {
        self.providers = providers
        self.scorer = scorer
        self.spreadTemplates = SpreadTemplateProvider()
    }

    public init() {
        // Justified zero-crop packing is the default interior layout: slots are
        // sized to each photo's own aspect, so nothing is cropped or zoomed.
        self.init(providers: [JustifiedProvider(), MasonryProvider(), GridProvider()],
                  scorer: LayoutScorer())
    }

    // MARK: - makeBook

    public func makeBook(title: String, photos: [PhotoRef], preset: PrintPreset,
                         style: BookStyle, seed: UInt64, contentsTitle: String? = nil) -> Book {
        var book = Book(title: title, presetID: preset.id, style: style)
        book.photoLibrary = photos
        let analyzed = PhotoAnalyzer.analyze(photos, order: style.photoOrder)
        guard !analyzed.isEmpty else { return book }

        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())

        // Cover: pages[0], full-bleed lead photo + title text zone. The lead
        // photo is the chronologically first (analyzed[0]); v1 default per
        // spec — the user can replace it in the editor.
        book.pages.append(makeCoverPage(photo: analyzed[0], title: title, ids: &ids))

        // Interior: paginate the full sequence (the lead photo also opens
        // the interior — duplicating the cover image inside is standard
        // photobook practice and keeps placeRemaining semantics simple).
        var previousPage: Page? = nil
        // Hero-spread caps: at most one auto-hero per time-cluster, and at least
        // `heroSpreadMinSpacing` standard pages between hero spreads. Both are
        // derived purely from photo data + emission order, so a book with no
        // qualifying hero consumes exactly the seeds/ids it did pre-B4.
        var heroClusters = Set<Int>()
        var pagesSinceHero = Self.heroSpreadMinSpacing   // first hero: no spacing gate
        var chapterTitle: String? = nil
        for indices in packedGroups(analyzed, preset: preset, style: style) {
            let groupPhotos = indices.map { analyzed[$0] }
            if let title = groupPhotos[0].ref.chapterTitle, title != chapterTitle {
                let opener = makeTitledPage(title: title, preset: preset, style: style) { ids.next() }
                book.pages.append(opener)
                previousPage = opener
                chapterTitle = title
            }
            // Auto-promote a lone ultra-wide panorama to a 2-page spread. The
            // master seed is consumed UNCONDITIONALLY for this group either way
            // so downstream pages stay byte-stable regardless of the branch.
            let groupSeed = master.next()
            if groupPhotos.count == 1,
               groupPhotos[0].ref.aspectRatio >= Self.panoramaAspectThreshold {
                let (spread, members) = buildSpread(
                    photos: groupPhotos, preset: preset, style: style, ids: &ids)
                book.spreads.append(spread)
                book.pages.append(contentsOf: members)
                previousPage = members.last
                continue
            }
            // Auto-promote a lone hero (importance ≥ threshold AND near-landscape)
            // to a full spread, subject to the per-cluster + spacing caps. Panorama
            // spreads (above) are a separate mechanism: they neither consume a
            // hero-cluster slot nor reset the spacing counter.
            if groupPhotos.count == 1,
               isHeroCandidate(groupPhotos[0]),
               !heroClusters.contains(groupPhotos[0].clusterIndex),
               pagesSinceHero >= Self.heroSpreadMinSpacing {
                let (spread, members) = buildSpread(
                    photos: groupPhotos, preset: preset, style: style, ids: &ids)
                book.spreads.append(spread)
                book.pages.append(contentsOf: members)
                previousPage = members.last
                heroClusters.insert(groupPhotos[0].clusterIndex)
                pagesSinceHero = 0
                continue
            }
            let page = makeStandardPage(photos: groupPhotos, preset: preset,
                                        style: style, needsTextZone: false,
                                        seed: groupSeed, previousPage: previousPage,
                                        ids: &ids)
            book.pages.append(page)
            previousPage = page
            pagesSinceHero += 1
        }

        // Back cover: minted LAST so every existing page ID stays byte-stable.
        if let backIdx = backCoverIndex(in: analyzed) {
            book.backCover = makeBackCoverPage(photo: analyzed[backIdx], ids: &ids)
        }
        if let contentsTitle, book.hasChapters {
            addContentsPage(to: &book, title: contentsTitle, preset: preset) { ids.next() }
        }
        return book
    }

    /// True when a lone photo qualifies for hero-spread promotion: content
    /// importance at or above `ImportanceWeight.heroThreshold` AND a
    /// near-landscape aspect (≥ `heroAspectThreshold`). Pure — no seeds/ids.
    private func isHeroCandidate(_ photo: AnalyzedPhoto) -> Bool {
        (photo.ref.importance ?? 0) >= ImportanceWeight.heroThreshold
            && photo.ref.aspectRatio >= Self.heroAspectThreshold
    }

    // MARK: - Spread construction

    /// Builds a `Spread` from `photos` plus its two sliced member `Page`s, with
    /// every slot sized to its photo's own aspect (zero crop) via
    /// `JustifiedSpreadLayout`. IDs are drawn from `ids` in a fixed order —
    /// spread id, left page id, right page id — and the photo slot ids are
    /// re-minted deterministically from the spread id, so the result is
    /// byte-stable. Spreads carry no text zone in v1.
    private func buildSpread(photos: [AnalyzedPhoto], preset: PrintPreset,
                             style: BookStyle,
                             ids: inout DeterministicIDGenerator) -> (Spread, [Page]) {
        let spreadID = ids.next()

        // Zero-crop frames on the double-wide canvas (spine at x = 0.5). Honor
        // the book edge style the same way JustifiedProvider does: no outer
        // margin unless framed, no gutter under borderless. Spreads are built
        // before member pages exist, so book-level `style.edgeStyle` is the
        // source (there is no per-page override yet to resolve).
        let margin = style.edgeStyle.hasOuterMargin ? style.pageMargin : 0
        let gutter = style.edgeStyle.keepsGutter ? style.gutter : 0
        let content = NormRect.full.inset(by: margin)
        let spreadAspect = 2 * preset.trimSize.aspectRatio
        let frames = JustifiedSpreadLayout.boxes(
            aspects: photos.map(\.ref.aspectRatio),
            content: content, spreadAspect: spreadAspect, gutter: gutter)

        // Bind photos into their boxes in order; crop stays .full (now matches
        // the frame aspect, so the whole photo shows). Serialize the boxes in
        // the origin so reopening never re-lays out.
        var photoSlots: [SpreadPhotoSlot] = []
        for (index, frame) in frames.enumerated() {
            // Bias the crop off the gutter when this slot straddles the spine
            // and the photo has a known salient center; otherwise keep .full.
            // Pure + deterministic — consumes no seeds/ids.
            let ref = photos[index].ref
            let crop = GutterSafeCrop.crop(
                slotFrame: frame,
                photoAspect: ref.aspectRatio,
                spreadAspect: spreadAspect,
                salientCenter: ref.salientCenter) ?? .full
            photoSlots.append(SpreadPhotoSlot(
                frame: frame,
                photoID: photos[index].id,
                crop: crop))
        }
        let origin = LayoutOrigin.generated(
            GeneratedLayoutParams(seed: Spread.stableSeed(for: spreadID), boxes: frames))

        // Re-mint the spread photo slot ids deterministically from the spread id.
        var slotIDs = Spread.slotIDGenerator(for: spreadID)
        for i in photoSlots.indices { photoSlots[i].id = slotIDs.next() }

        let spread = Spread(id: spreadID, origin: origin,
                            photoSlots: photoSlots, textSlots: [])
        let sliced = spread.slice()
        let leftID = ids.next()
        let rightID = ids.next()
        let leftPage = Page(id: leftID, role: .standard, origin: origin,
                            photoSlots: sliced.left.photoSlots,
                            textSlots: sliced.left.textSlots,
                            isLocked: false, spreadID: spreadID, half: .left)
        let rightPage = Page(id: rightID, role: .standard, origin: origin,
                             photoSlots: sliced.right.photoSlots,
                             textSlots: sliced.right.textSlots,
                             isLocked: false, spreadID: spreadID, half: .right)
        return (spread, [leftPage, rightPage])
    }

    // MARK: - Spread template strip

    /// Spread templates offered for the spread `spreadID`: every bundled
    /// template whose `photoCount` equals the spread's CURRENT photo count
    /// (v1: no photo add/remove via templates, so other counts are excluded
    /// entirely rather than shown disabled). `preset` is accepted for a
    /// future aspect-aware filter; v1 doesn't use it. Empty for an unknown
    /// `spreadID`.
    public func spreadLayoutOptions(for spreadID: UUID, in book: Book, preset: PrintPreset)
        -> [SpreadTemplateProvider.Template] {
        guard let spread = book.spreads.first(where: { $0.id == spreadID }) else { return [] }
        return spreadTemplates.rawTemplates(forPhotoCount: spread.photoSlots.count)
    }

    /// Applies template `templateID` to spread `spreadID`: rebinds the
    /// spread's existing photos, IN THEIR CURRENT `photoSlots` ORDER (index 0
    /// = dominant), to the template's frames — same photo count required, so
    /// this never adds/removes photos. Per-slot crop is recomputed via
    /// `GutterSafeCrop` exactly like `buildSpread` (a straddling slot with a
    /// known salient center gets biased off the gutter; everything else keeps
    /// `.full`), and the two member pages are re-sliced from the new spread.
    ///
    /// No-op (returns `book` unchanged) when `spreadID` is unknown OR
    /// `templateID` isn't a template for the spread's CURRENT photo count
    /// (covers both "wrong count" and "unknown id" with one lookup).
    ///
    /// Design choice: template frames are authored full-canvas and applied
    /// AS-IS — no page-margin inset. Unlike `buildSpread`'s EdgeStyle-aware
    /// justified layout, a hand-designed template's frames (its own borders/
    /// gaps) are a deliberate part of the design, not a raw content box.
    ///
    /// Determinism: the spread `id` is unchanged, and sliced-page ids are
    /// re-derived by `Spread.slice()` from that same id, so re-slicing is
    /// byte-stable. New spread-slot ids come from `Spread.slotIDGenerator` —
    /// the same shared source `buildSpread` uses — so the same spread id +
    /// same photo count always yields the same slot ids, and applying the
    /// same template twice is byte-identical.
    public func applySpreadTemplate(_ templateID: String, to spreadID: UUID, in book: Book,
                                    preset: PrintPreset) -> Book {
        guard let spreadIdx = book.spreads.firstIndex(where: { $0.id == spreadID }) else { return book }
        let photoIDs = book.spreads[spreadIdx].photoSlots.map(\.photoID)
        guard let template = spreadTemplates.rawTemplates(forPhotoCount: photoIDs.count)
            .first(where: { $0.id == templateID }) else { return book }

        let analyzedByID = analyzedLibrary(of: book)
        let spreadAspect = 2 * preset.trimSize.aspectRatio
        var photoSlots: [SpreadPhotoSlot] = []
        for (index, frame) in template.photoFrames.enumerated() {
            let photoID = photoIDs[index]
            let ref = photoID.flatMap { analyzedByID[$0]?.ref }
            let crop = ref.map { GutterSafeCrop.filling(frame, with: $0, spreadAspect: spreadAspect) } ?? .full
            photoSlots.append(SpreadPhotoSlot(frame: frame, photoID: photoID, crop: crop))
        }
        var slotIDs = Spread.slotIDGenerator(for: spreadID)
        for i in photoSlots.indices { photoSlots[i].id = slotIDs.next() }

        let origin = LayoutOrigin.template(id: templateID)
        let newSpread = Spread(id: spreadID, origin: origin, photoSlots: photoSlots, textSlots: [])
        let sliced = newSpread.slice()

        var result = book
        result.spreads[spreadIdx] = newSpread
        guard let leftIdx = result.pages.firstIndex(where: { $0.spreadID == spreadID && $0.half == .left }),
              let rightIdx = result.pages.firstIndex(where: { $0.spreadID == spreadID && $0.half == .right })
        else { return result }   // defensive: spread with no member pages (shouldn't happen)
        result.pages[leftIdx].origin = origin
        result.pages[leftIdx].photoSlots = sliced.left.photoSlots
        result.pages[rightIdx].origin = origin
        result.pages[rightIdx].photoSlots = sliced.right.photoSlots
        // Text the user put on the photos stays: templates have none of their own.
        return result
    }

    /// The cover layout is fixed (full-bleed hero + centered title band),
    /// not provider-chosen; the symbolic origin id records that. Renderers
    /// read `photoSlots`/`textSlots` directly and never re-resolve origins.
    private func makeCoverPage(photo: AnalyzedPhoto, title: String,
                               ids: inout DeterministicIDGenerator) -> Page {
        Page(id: ids.next(),
             role: .cover,
             origin: .template(id: "cover-hero"),
             photoSlots: [PhotoSlot(id: ids.next(), frame: .full,
                                    photoID: photo.id, crop: .full, isLocked: false)],
             textSlots: [TextSlot(id: ids.next(),
                                  frame: NormRect(x: 0.08, y: 0.40, width: 0.84, height: 0.20),
                                  text: StyledText(string: title, fontName: "",
                                                   pointSizeFactor: 0.07,
                                                   colorHex: "#FFFFFF", alignment: .center),
                                  isLocked: false)],
             isLocked: false)
    }

    /// Puts a table of contents after the cover. `Book.refreshContents` keeps
    /// it current from then on.
    public func addContentsPage(to book: inout Book, title: String, preset: PrintPreset,
                                nextID: () -> UUID = { UUID() }) {
        var page = makeTitledPage(title: title, preset: preset, style: book.style,
                                  contentsOf: book.pages.count { $0.chapterTitle != nil }, nextID: nextID)
        // Large for a short list; `refreshContents` shrinks a long one to fit.
        page.textSlots[1].text.pointSizeFactor = 18 / (preset.trimSize.height * 72)
        book.pages.insert(page, at: book.pages.first?.role == .cover ? 1 : 0)
        book.refreshContents()
    }

    /// Opens a chapter (its folder's name and an empty box for an intro) or
    /// holds the contents. Locked like any written text, so no rebuild flows
    /// photos across it.
    private func makeTitledPage(title: String, preset: PrintPreset, style: BookStyle,
                                contentsOf chapters: Int? = nil, nextID: () -> UUID) -> Page {
        let layout = chapters.map { TextLayouts.contents(style: style, pageSize: preset.trimSize, chapters: $0) }
            ?? TextLayouts.opener(style: style, pageSize: preset.trimSize, seed: 0)
        let pageID = nextID()
        let slots = zip(layout.textRoles, layout.textSlotFrames).map { role, frame -> TextSlot in
            let isBody = role == .body
            let text = StyledText(string: isBody ? "" : title,
                                  style: style.text(role, pageHeight: preset.trimSize.height))
            return TextSlot(id: nextID(), frame: frame, text: text, isLocked: true,
                            isTopAligned: true, isContents: isBody && chapters != nil ? true : nil,
                            isTitle: isBody ? nil : true)
        }
        var page = Page(id: pageID, origin: layout.origin, textSlots: slots)
        page.fitTitle(pageSize: preset.trimSize)
        return page
    }

    /// The back cover: a full-bleed hero, no text (the title lives on the front
    /// and the spine). Symbolic origin, same as the front cover.
    private func makeBackCoverPage(photo: AnalyzedPhoto,
                                   ids: inout DeterministicIDGenerator) -> Page {
        Page(id: ids.next(),
             role: .backCover,
             origin: .template(id: "backcover-hero"),
             photoSlots: [PhotoSlot(id: ids.next(), frame: .full,
                                    photoID: photo.id, crop: .full, isLocked: false)],
             textSlots: [],
             isLocked: false)
    }

    /// Index into `analyzed` of the back-cover photo: highest `importance`
    /// (nil → 0) among all photos EXCEPT the front (`analyzed[0]`), earliest on
    /// ties. `nil` when there is no second photo.
    private func backCoverIndex(in analyzed: [AnalyzedPhoto]) -> Int? {
        guard analyzed.count >= 2 else { return nil }
        var best = 1
        for i in 2..<analyzed.count {
            if (analyzed[i].ref.importance ?? 0) > (analyzed[best].ref.importance ?? 0) {
                best = i    // strict `>` keeps the earliest index on ties
            }
        }
        return best
    }

    // MARK: - reshuffle

    /// Re-picks layouts (NOT pagination — photo→page grouping is stable) for
    /// every reshuffleable page in scope, with a new seed. A page is
    /// reshuffleable only when neither it nor any of its slots is locked —
    /// the conservative reading of "locked pages/slots untouched". Manual
    /// edits auto-lock their slot (spec), so user work always survives.
    public func reshuffle(_ book: Book, scope: ReshuffleScope, preset: PrintPreset,
                          seed: UInt64) -> Book {
        var result = book
        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())
        let analyzedByID = analyzedLibrary(of: book)

        for index in result.pages.indices {
            let page = result.pages[index]
            // Consume one seed per page UNCONDITIONALLY so a page's new seed
            // never depends on which other pages are locked or in scope.
            let pageSeed = master.next()

            guard page.role == .standard else { continue }
            if case .page(let targetID) = scope, page.id != targetID { continue }
            guard isReshuffleable(page) else { continue }

            let photos = page.photoSlots.compactMap { slot in
                slot.photoID.flatMap { analyzedByID[$0] }
            }
            guard !photos.isEmpty else { continue }

            let previous = index > 0 ? result.pages[index - 1] : nil
            var newPage = makeStandardPage(photos: photos, preset: preset, style: book.style,
                                           needsTextZone: !page.textSlots.isEmpty,
                                           seed: pageSeed, previousPage: previous, ids: &ids,
                                           pageEdgeStyle: page.edgeStyleOverride)
            newPage.id = page.id        // page identity survives (undo, thumbnails)
            newPage.edgeStyleOverride = page.edgeStyleOverride  // preserve override
            newPage.backgroundColorHex = page.backgroundColorHex  // preserve bg override
            result.pages[index] = newPage
        }
        return result
    }

    private func isReshuffleable(_ page: Page) -> Bool {
        !page.isLocked && !page.hasTextLayout
            && page.photoSlots.allSatisfy { !$0.isLocked }
            && page.textSlots.allSatisfy { !$0.isLocked }
    }

    // MARK: - alternatives

    /// Pre-scored candidates for one page, best first. Seeded by the page's
    /// own identity, so the "try next layout" strip is stable across calls.
    public func alternatives(for pageID: UUID, in book: Book, preset: PrintPreset,
                             limit: Int) -> [LayoutCandidate] {
        guard limit > 0,
              let index = book.pages.firstIndex(where: { $0.id == pageID }),
              !book.pages[index].hasTextLayout else { return [] }
        let page = book.pages[index]
        let analyzedByID = analyzedLibrary(of: book)
        let photos = page.photoSlots.compactMap { slot in
            slot.photoID.flatMap { analyzedByID[$0] }
        }
        guard !photos.isEmpty else { return [] }

        let effectiveEdgeStyle = page.edgeStyleOverride ?? book.style.edgeStyle
        let context = LayoutContext(pageSize: preset.trimSize, style: book.style,
                                    needsTextZone: !page.textSlots.isEmpty,
                                    seed: Self.stableSeed(for: pageID),
                                    edgeStyle: effectiveEdgeStyle)
        let previous = index > 0 ? book.pages[index - 1] : nil
        return scoredCandidates(photos: photos, context: context, previousPage: previous)
            .prefix(limit)
            .map(\.candidate)
    }

    // MARK: - edgeStyleCandidate

    /// Best layout candidate for the page's CURRENT photo count under an
    /// explicit `edgeStyle`. Used to re-frame a page to another edge mode even
    /// when it is locked — an explicit edge-style change is a deliberate
    /// instruction that overrides the reshuffle lock gate. Returns `nil` for an
    /// unknown id, a text layout or a page with no bound photos.
    public func edgeStyleCandidate(for pageID: UUID, in book: Book,
                                   edgeStyle: EdgeStyle, preset: PrintPreset) -> LayoutCandidate? {
        guard let idx = book.pages.firstIndex(where: { $0.id == pageID }),
              !book.pages[idx].hasTextLayout else { return nil }
        let page = book.pages[idx]
        let analyzedByID = analyzedLibrary(of: book)
        let photos = page.photoSlots.compactMap { slot in
            slot.photoID.flatMap { analyzedByID[$0] }
        }
        guard !photos.isEmpty else { return nil }
        let context = LayoutContext(pageSize: preset.trimSize, style: book.style,
                                    needsTextZone: !page.textSlots.isEmpty,
                                    seed: Self.stableSeed(for: pageID),
                                    edgeStyle: edgeStyle)
        let previous = idx > 0 ? book.pages[idx - 1] : nil
        return scoredCandidates(photos: photos, context: context,
                                previousPage: previous).first?.candidate
    }

    // MARK: - repaginate

    /// Adjusts the photo count on the page identified by `pageID` by `delta`
    /// (any non-zero integer; the resulting first-page count is clamped to
    /// `1...min(maxPhotosPerPage, runPhotoCount)`) and reflows the contiguous
    /// downstream run of reshuffleable standard pages. Locked pages, cover
    /// pages, and pages above `pageID` are never touched. Returns `book`
    /// unchanged for any no-op condition.
    public func repaginate(_ book: Book, fromPageID pageID: UUID, delta: Int,
                           preset: PrintPreset, seed: UInt64) -> Book {
        guard let run = downstreamRun(from: pageID, in: book) else { return book }
        let runPhotos = run.photos

        // Compute newFirst; guard no-op conditions.
        let currentFirst = book.pages[run.range.lowerBound].photoSlots.count
        if delta > 0 && runPhotos.count <= currentFirst { return book }
        if delta < 0 && currentFirst == 1 { return book }

        let newFirst = min(Paginator.maxPhotosPerPage, runPhotos.count,
                           max(1, currentFirst + delta))
        if newFirst == currentFirst { return book }

        return reflow(book, range: run.range, photos: runPhotos, firstCount: newFirst,
                      preset: preset, seed: seed)
    }

    /// Makes room for a raised `userWeight` without moving the photo: `pageID`
    /// keeps `photoID` and shrinks to the photo's page capacity, and the
    /// photos it gives up flow into the downstream run. Pages above `pageID`
    /// are never touched, so `pageID` stays where the user is looking. Returns
    /// `book` unchanged when the page already fits or can't reflow.
    public func repaginate(_ book: Book, fromPageID pageID: UUID, holding photoID: PhotoID,
                           preset: PrintPreset, seed: UInt64) -> Book {
        guard let run = downstreamRun(from: pageID, in: book) else { return book }
        let onPage = book.pages[run.range.lowerBound].photoSlots.filter { $0.photoID != nil }.count
        guard let held = run.photos.firstIndex(where: { $0.id == photoID }), held < onPage else {
            return book
        }
        let newFirst = min(onPage, PagePacker.pageCapacity(of: run.photos[held]))
        guard newFirst < onPage else { return book }

        var photos = run.photos
        if held >= newFirst {
            photos.insert(photos.remove(at: held), at: newFirst - 1)
        }
        return reflow(book, range: run.range, photos: photos, firstCount: newFirst,
                      preset: preset, seed: seed)
    }

    /// The contiguous reshuffleable run starting at `pageID` and its photos in
    /// order. nil unless `pageID` is standard, reshuffleable and NOT a spread
    /// member; the run stops at any spread member so a spread bounds the run
    /// and is never re-paginated through.
    private func downstreamRun(from pageID: UUID, in book: Book)
        -> (range: Range<Int>, photos: [AnalyzedPhoto])? {
        guard let idx = book.pages.firstIndex(where: { $0.id == pageID }),
              book.pages[idx].role == .standard,
              book.pages[idx].spreadID == nil,
              isReshuffleable(book.pages[idx]) else { return nil }

        let end = reflowableRunEnd(in: book.pages, from: idx + 1) ?? idx + 1

        let analyzedByID = analyzedLibrary(of: book)
        let photos: [AnalyzedPhoto] = book.pages[idx..<end].flatMap { page in
            page.photoSlots.compactMap { slot in
                slot.photoID.flatMap { analyzedByID[$0] }
            }
        }
        return (idx..<end, photos)
    }

    /// Replaces the pages in `range` with `photos` re-paginated, the first
    /// `firstCount` pinned to the first page and the rest packed after it.
    private func reflow(_ book: Book, range: Range<Int>, photos: [AnalyzedPhoto], firstCount: Int,
                        preset: PrintPreset, seed: UInt64) -> Book {
        let idx = range.lowerBound

        // Re-paginate the run with the first group pinned.
        let remainder = Array(photos[firstCount...])
        let remainderGroups = packedGroups(remainder, preset: preset, style: book.style)
        var newGroups: [[Int]] = [Array(0..<firstCount)]
        for g in remainderGroups {
            newGroups.append(g.map { $0 + firstCount })
        }

        // Build new pages, reusing old page IDs positionally.
        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())
        let oldRunPages = Array(book.pages[range])

        var newRunPages: [Page] = []
        for (k, group) in newGroups.enumerated() {
            let groupPhotos = group.map { photos[$0] }
            let needsTextZone = k < oldRunPages.count ? !oldRunPages[k].textSlots.isEmpty : false
            let prevPage: Page? = k == 0
                ? (idx > 0 ? book.pages[idx - 1] : nil)
                : newRunPages[k - 1]
            var newPage = makeStandardPage(photos: groupPhotos, preset: preset,
                                           style: book.style, needsTextZone: needsTextZone,
                                           seed: master.next(), previousPage: prevPage,
                                           ids: &ids)
            // Reuse the old page ID positionally when available.
            if k < oldRunPages.count {
                newPage.id = oldRunPages[k].id
                newPage.edgeStyleOverride = oldRunPages[k].edgeStyleOverride
                newPage.backgroundColorHex = oldRunPages[k].backgroundColorHex
            }
            newRunPages.append(newPage)
        }

        // Splice.
        var result = book
        result.pages = Array(book.pages[..<idx]) + newRunPages + Array(book.pages[range.upperBound...])
        return result
    }

    // MARK: - repaginateBook

    /// Re-paginates every maximal run of reshuffleable standard, non-spread
    /// interior pages, regrouping each run's photos with the weight-consuming
    /// void-fill packer — so a raised `userWeight` lands its photo on a
    /// less-crowded page. Cover pages, locked pages/slots, and spread members
    /// bound the runs and are copied verbatim, so manual edits and spreads
    /// survive. Photo order within a run is preserved; old page IDs (and
    /// edge-style/background overrides) are reused positionally.
    public func repaginateBook(_ book: Book, preset: PrintPreset, seed: UInt64) -> Book {
        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())
        let analyzedByID = analyzedLibrary(of: book)
        let pages = book.pages

        var newPages: [Page] = []
        var index = 0
        while index < pages.count {
            let page = pages[index]
            guard let end = reflowableRunEnd(in: pages, from: index) else {
                newPages.append(page)                     // cover / locked / spread member: pinned
                index += 1
                continue
            }
            let runPages = Array(pages[index..<end])
            let runPhotos: [AnalyzedPhoto] = runPages.flatMap { p in
                p.photoSlots.compactMap { $0.photoID.flatMap { analyzedByID[$0] } }
            }
            guard !runPhotos.isEmpty else {
                newPages.append(contentsOf: runPages)
                index = end
                continue
            }
            var prev: Page? = newPages.last
            for (k, group) in packedGroups(runPhotos, preset: preset, style: book.style).enumerated() {
                let groupPhotos = group.map { runPhotos[$0] }
                // Text zones are positional, not content-following (same contract as repaginate): a regrouped run keeps text zones at the same page positions.
                var newPage = makeStandardPage(
                    photos: groupPhotos, preset: preset, style: book.style,
                    needsTextZone: k < runPages.count ? !runPages[k].textSlots.isEmpty : false,
                    seed: master.next(), previousPage: prev, ids: &ids,
                    pageEdgeStyle: k < runPages.count ? runPages[k].edgeStyleOverride : nil)
                if k < runPages.count {
                    newPage.id = runPages[k].id
                    // pageEdgeStyle above drives layout geometry; this persists the field.
                    newPage.edgeStyleOverride = runPages[k].edgeStyleOverride
                    newPage.backgroundColorHex = runPages[k].backgroundColorHex
                }
                newPages.append(newPage)
                prev = newPage
            }
            index = end
        }
        var result = book
        result.pages = newPages
        return result
    }

    /// End (exclusive) of the maximal reflowable run starting at `start` —
    /// standard, non-spread, unlocked pages — or nil if `pages[start]` is pinned.
    /// An empty page is pinned too: someone put it there.
    private func reflowableRunEnd(in pages: [Page], from start: Int) -> Int? {
        func reflowable(_ p: Page) -> Bool { p.role == .standard && p.spreadID == nil && !p.isBlank && isReshuffleable(p) }
        guard start < pages.count, reflowable(pages[start]) else { return nil }
        var end = start + 1
        while end < pages.count, reflowable(pages[end]) { end += 1 }
        return end
    }

    /// Switches the book's photo order: sorts the photos of all reflowable
    /// runs (same runs as `repaginateBook`) together by capture date, refills
    /// the runs' slots in page order (each run keeps its photo count), then
    /// repaginates. Cover, locked pages/slots and spread members stay pinned.
    public func resequence(_ book: Book, order: PhotoOrder, preset: PrintPreset, seed: UInt64) -> Book {
        var result = book
        result.style.photoOrder = order
        // One section for the whole book, or one per chapter: text pages then
        // separate them, and no photo may cross an opener.
        let hasChapters = book.photoLibrary.contains { $0.chapter != nil }
        var sections: [[Int]] = [[]]
        var index = 0
        while index < result.pages.count {
            if let end = reflowableRunEnd(in: result.pages, from: index) {
                sections[sections.count - 1].append(contentsOf: index..<end)
                index = end
            } else {
                if hasChapters, result.pages[index].hasTextLayout { sections.append([]) }
                index += 1
            }
        }
        let library = Dictionary(book.photoLibrary.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for section in sections {
            let ids = section.flatMap { result.pages[$0].photoSlots.compactMap(\.photoID) }
            let refs = ids.compactMap { library[$0] }
            // An id missing from the library has no date to sort by: keep the order.
            guard refs.count == ids.count else { continue }
            var sorted = PhotoAnalyzer.analyze(refs, order: order).map(\.id)[...]
            for p in section {
                for s in result.pages[p].photoSlots.indices where result.pages[p].photoSlots[s].photoID != nil {
                    result.pages[p].photoSlots[s].photoID = sorted.popFirst()
                }
            }
        }
        return repaginateBook(result, preset: preset, seed: seed)
    }

    // MARK: - layoutOptions

    /// Layout choices for the selected page grouped by photo count, high → low.
    /// Feasible counts run `1 ... min(maxPhotosPerPage, runPhotoCount)` where
    /// `runPhotoCount` is the photos available in the page's downstream
    /// reflowable run (the same run `repaginate` reflows). Each count's
    /// candidates come from the existing providers via the scoring path; the
    /// first `N` run photos drive orientation ranking. Empty for ineligible
    /// pages (non-standard, spread member, locked).
    public func layoutOptions(for pageID: UUID, in book: Book, preset: PrintPreset)
        -> [(count: Int, candidates: [LayoutCandidate])] {
        guard let idx = book.pages.firstIndex(where: { $0.id == pageID }),
              book.pages[idx].role == .standard,
              book.pages[idx].spreadID == nil,
              isReshuffleable(book.pages[idx]) else { return [] }

        // Downstream reflowable run [idx, end) — identical bound to repaginate.
        let end = reflowableRunEnd(in: book.pages, from: idx + 1) ?? idx + 1
        let analyzedByID = analyzedLibrary(of: book)
        let runPhotos: [AnalyzedPhoto] = book.pages[idx..<end].flatMap { page in
            page.photoSlots.compactMap { slot in slot.photoID.flatMap { analyzedByID[$0] } }
        }
        let maxCount = min(Paginator.maxPhotosPerPage, runPhotos.count)
        guard maxCount >= 1 else { return [] }

        let effectiveEdgeStyle = book.pages[idx].edgeStyleOverride ?? book.style.edgeStyle
        let needsTextZone = !book.pages[idx].textSlots.isEmpty
        let previous = idx > 0 ? book.pages[idx - 1] : nil

        var result: [(count: Int, candidates: [LayoutCandidate])] = []
        var n = maxCount
        while n >= 1 {
            let firstN = Array(runPhotos.prefix(n))
            let context = LayoutContext(pageSize: preset.trimSize, style: book.style,
                                        needsTextZone: needsTextZone,
                                        seed: Self.stableSeed(for: pageID) &+ UInt64(n),
                                        edgeStyle: effectiveEdgeStyle)
            let scored = scoredCandidates(photos: firstN, context: context, previousPage: previous)
            result.append((count: n, candidates: Self.diverseOptions(scored)))
            n -= 1
        }
        return result
    }

    // MARK: - textLayouts

    /// Layouts that give text a block of its own on the page, around the
    /// photos it already has (none = a text-only page). Offered even when the
    /// page's slots are locked, since picking one is a deliberate edit. Never
    /// offers a layout with fewer boxes than the page has written texts. With
    /// `height`, the photos leave the text already written the room it needs.
    public func textLayouts(for pageID: UUID, in book: Book, preset: PrintPreset,
                            height: TextHeight? = nil) -> [LayoutCandidate] {
        guard let page = book.pages.first(where: { $0.id == pageID }),
              page.role == .standard, page.spreadID == nil, !page.isLocked else { return [] }
        let library = analyzedLibrary(of: book)
        let texts = page.textSlots.filter { !$0.text.string.isEmpty }, written = texts.count
        // A title or a long text never ends up in a box for a small note.
        let needed = texts.compactMap(\.styleRole).filter { $0 == .title || $0 == .body }
        // Of two layouts that look the same, one with a title and one without,
        // the one that suits the texts is offered: does one read like a title?
        let largest = texts.map(\.text.pointSizeFactor).max() ?? 0
        let hasTitle = texts.contains { slot in
            slot.styleRole == .title || slot.styleRole == .heading || slot.styleRole == nil && slot.text.pointSizeFactor == largest
                && texts.allSatisfy { $0.id == slot.id || $0.text.pointSizeFactor * 1.2 < largest }
        }
        var titleFirst = texts
        if let title = texts.titleIndex { titleFirst.insert(titleFirst.remove(at: title), at: 0) }
        // What each text takes in a box for text, at a width.
        let normal = book.style.bodyPoints(pageHeight: preset.trimSize.height)
        var measured: [[Int]: Double] = [:]
        func need(_ text: Int, _ width: Double, small: Bool = false) -> Double {
            // Many layouts share a width or nearly so: measure in steps of 1%.
            let step = Int(width * 100 + 1e-6), key = [text, step, small ? 1 : 0]
            if let known = measured[key] { return known }
            var slot = texts[text]
            if !slot.isBody, slot.isContents != true {
                slot.text.style = book.style.text(.body, pageHeight: preset.trimSize.height)
                (slot.isTopAligned, slot.isTitle, slot.role) = (true, nil, nil)
            }
            if small { slot.text.pointSizeFactor = max(5, normal - 2) / (preset.trimSize.height * 72) }
            let result = height?(slot, Double(step) / 100) ?? 0
            measured[key] = result
            return result
        }
        /// Does every box for text hold the text that goes into it?
        func holdsTexts(_ layout: LayoutCandidate) -> Bool {
            // A text alone may be set smaller; several keep one size.
            let small = page.fitsText != false && layout.textRoles.count { $0 == .body } == 1
            return zip(layout.placement(of: texts), zip(layout.textRoles, layout.textSlotFrames)).allSatisfy { text, box in
                guard let text, box.0 == .body else { return true }
                return need(text, box.1.width, small: small) <= box.1.height + 1e-9
            }
        }
        func layouts(_ room: TextRoom?, fitting: Bool) -> [LayoutCandidate] {
            let base = TextLayouts.candidates(
                aspects: page.photoSlots.compactMap { slot in
                    slot.photoID.map { library[$0]?.ref.aspectRatio ?? 1 }
                },
                pageSize: preset.trimSize, style: book.style, seed: Self.stableSeed(for: pageID),
                texts: written, room: room)
            let several = written < 2 ? [] : base.flatMap { layout in
                let order = layout.textRoles.contains(.title) ? titleFirst : texts
                return TextLayouts.several(layout, letters: order.map(\.text.string.count),
                                           pageSize: preset.trimSize, style: book.style, seed: Self.stableSeed(for: pageID),
                                           need: height == nil ? nil : { place, width in
                                               need(texts.firstIndex { $0.id == order[place].id } ?? place, width)
                                           })
            }
            let usable = (base + several).filter { layout in
                layout.textSlotFrames.count >= written
                    && (!needed.contains(.title) || layout.textRoles.contains(.title))
                    && (!layout.textRoles.contains(.caption) || needed.allSatisfy(layout.textRoles.contains)
                        && needed.count <= layout.textRoles.count { $0 != .caption })
            }
            .filter { !fitting || holdsTexts($0) }
            guard written > 1 else { return usable }
            return usable.filter { layout in
                layout.textRoles.contains(.title) == hasTitle || !usable.contains {
                    $0.textRoles.contains(.title) == hasTitle && $0.looksLike(layout)
                }
            }
        }
        let main = texts.indices.filter { texts[$0].isBody }.max { texts[$0].text.string.count < texts[$1].text.string.count }
        let gap = book.style.gutter * 2 * min(1, preset.trimSize.aspectRatio)
        let others = texts.indices.filter { $0 != main && texts[$0].isTitle != true && texts[$0].isContents != true }
        let room = height.flatMap {
            page.textRoom(pageSize: preset.trimSize, style: book.style, keepsBoxes: false, height: $0) { width in
                others.reduce(0) { $0 + max(need($1, width), 0.42 / preset.trimSize.height) + gap }
            }
        }
        let fitting = layouts(room, fitting: height != nil && written > 1)
        // Text too long for any layout: offer them all, and the page warns.
        return fitting.isEmpty ? layouts(nil, fitting: false) : fitting
    }

    // MARK: - convert / revert spreads

    /// Merges the standard page `leftPageID` and its facing partner (the NEXT
    /// page) into a single first-class spread. Both must be interior standard
    /// pages, reshuffleable, and not already spread members. Their photos are
    /// gathered left-to-right and packed by `JustifiedSpreadLayout` so every
    /// slot is sized to its photo's own aspect (zero crop — the whole photo
    /// shows). The two pages are replaced by sliced member pages bound to the
    /// new spread. Ineligible input returns `book` unchanged.
    public func convertToSpread(_ book: Book, leftPageID: UUID, preset: PrintPreset,
                                seed: UInt64) -> Book {
        guard let idx = book.pages.firstIndex(where: { $0.id == leftPageID }),
              idx + 1 < book.pages.count,
              idx > 0 else { return book }   // cover (pages[0]) is never a member
        let left = book.pages[idx]
        let right = book.pages[idx + 1]
        guard left.role == .standard, right.role == .standard,
              left.spreadID == nil, right.spreadID == nil,
              isReshuffleable(left), isReshuffleable(right) else { return book }

        let analyzedByID = analyzedLibrary(of: book)
        let photos: [AnalyzedPhoto] = (left.photoSlots + right.photoSlots)
            .compactMap { $0.photoID.flatMap { analyzedByID[$0] } }
        guard !photos.isEmpty else { return book }

        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())
        let (spread, members) = buildSpread(photos: photos, preset: preset,
                                            style: book.style, ids: &ids)

        var result = book
        result.pages.replaceSubrange(idx...(idx + 1), with: members)
        result.spreads.append(spread)
        return result
    }

    /// Removes the spread `spreadID` and rebuilds its two member pages as
    /// independent standard pages, laid out from their photos via the normal
    /// scoring path. The spread's photos are split across the two pages by the
    /// canvas-frame center of the slot they occupied (x < 0.5 → left page).
    /// Cleared bindings. Unknown id returns `book` unchanged.
    public func revertSpread(_ book: Book, spreadID: UUID, preset: PrintPreset,
                             seed: UInt64) -> Book {
        guard let spread = book.spreads.first(where: { $0.id == spreadID }),
              let leftIdx = book.pages.firstIndex(where: {
                  $0.spreadID == spreadID && $0.half == .left
              }),
              let rightIdx = book.pages.firstIndex(where: {
                  $0.spreadID == spreadID && $0.half == .right
              }) else { return book }

        let analyzedByID = analyzedLibrary(of: book)
        // Split the spread's photos by their slot's canvas-frame center x.
        var leftPhotos: [AnalyzedPhoto] = []
        var rightPhotos: [AnalyzedPhoto] = []
        for slot in spread.photoSlots {
            guard let photoID = slot.photoID, let photo = analyzedByID[photoID] else { continue }
            let centerX = slot.frame.x + slot.frame.width / 2
            if centerX < Spread.gutter { leftPhotos.append(photo) }
            else { rightPhotos.append(photo) }
        }

        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())

        let oldLeft = book.pages[leftIdx]
        let oldRight = book.pages[rightIdx]
        let lowIdx = min(leftIdx, rightIdx)
        let beforePage = lowIdx > 0 ? book.pages[lowIdx - 1] : nil

        func rebuild(_ photos: [AnalyzedPhoto], reuseID: UUID, background: String?,
                     previous: Page?) -> Page {
            guard !photos.isEmpty else {
                // No photos on this side: an empty single full-bleed page.
                return Page(id: reuseID, role: .standard,
                            origin: .template(id: "one-full-bleed"),
                            photoSlots: [], textSlots: [], isLocked: false,
                            backgroundColorHex: background)
            }
            var page = makeStandardPage(photos: photos, preset: preset, style: book.style,
                                        needsTextZone: false, seed: master.next(),
                                        previousPage: previous, ids: &ids)
            page.id = reuseID
            page.backgroundColorHex = background  // preserve bg override across revert
            return page
        }

        var newLeft = rebuild(leftPhotos, reuseID: oldLeft.id,
                              background: oldLeft.backgroundColorHex, previous: beforePage)
        var newRight = rebuild(rightPhotos, reuseID: oldRight.id,
                               background: oldRight.backgroundColorHex, previous: newLeft)
        newLeft.textSlots += oldLeft.textSlots
        newRight.textSlots += oldRight.textSlots

        var result = book
        // Replace in original positional order (left member then right member).
        if leftIdx < rightIdx {
            result.pages[leftIdx] = newLeft
            result.pages[rightIdx] = newRight
        } else {
            result.pages[rightIdx] = newRight
            result.pages[leftIdx] = newLeft
        }
        result.spreads.removeAll { $0.id == spreadID }
        return result
    }

    // MARK: - placeRemaining

    /// Paginates every library photo not yet placed in any slot onto new
    /// pages appended at the (unlocked) tail. Existing pages are untouched.
    public func placeRemaining(_ book: Book, preset: PrintPreset, seed: UInt64) -> Book {
        var placed = Set<PhotoID>()
        for page in book.pages {
            for slot in page.photoSlots {
                if let photoID = slot.photoID { placed.insert(photoID) }
            }
        }
        let remaining = book.photoLibrary.filter { !placed.contains($0.id) }
        guard !remaining.isEmpty else { return book }

        var result = book
        var master = SplitMix64(seed: seed)
        var ids = DeterministicIDGenerator(seed: master.next())
        let analyzed = PhotoAnalyzer.analyze(remaining, order: book.style.photoOrder)
        var previousPage = result.pages.last
        for indices in packedGroups(analyzed, preset: preset, style: book.style) {
            let page = makeStandardPage(photos: indices.map { analyzed[$0] }, preset: preset,
                                        style: book.style, needsTextZone: false,
                                        seed: master.next(), previousPage: previousPage,
                                        ids: &ids)
            result.pages.append(page)
            previousPage = page
        }
        return result
    }

    // MARK: - Shared internals

    /// Laid-out photo coverage of `photos` on a page of `preset`/`style`, in
    /// [0,1] of the content area (margin excluded). Uses a fixed seed so the
    /// packing decision is deterministic and independent of per-page seeds.
    private func coverage(of photos: [AnalyzedPhoto], preset: PrintPreset, style: BookStyle) -> Double {
        guard !photos.isEmpty else { return 0 }
        let context = LayoutContext(pageSize: preset.trimSize, style: style,
                                    needsTextZone: false, seed: 0, edgeStyle: style.edgeStyle)
        guard let frames = scoredCandidates(photos: photos, context: context,
                                            previousPage: nil).first?.candidate.photoSlotFrames,
              !frames.isEmpty else { return 0 }
        let slotArea = frames.reduce(0.0) { $0 + $1.width * $1.height }
        let margin = style.edgeStyle.hasOuterMargin ? style.pageMargin : 0
        let content = NormRect.full.inset(by: margin)
        let contentArea = content.width * content.height
        return contentArea > 0 ? slotArea / contentArea : 0
    }

    /// Pack photos into page groups using the void-fill greedy packer.
    private func packedGroups(_ analyzed: [AnalyzedPhoto], preset: PrintPreset,
                              style: BookStyle) -> [[Int]] {
        // Folder by folder, so no page mixes two of them.
        var groups: [[Int]] = []
        var start = 0
        while start < analyzed.count {
            let end = analyzed[start...].firstIndex { $0.ref.chapter != analyzed[start].ref.chapter }
                ?? analyzed.count
            groups += PagePacker.pack(photos: Array(analyzed[start..<end])) { pagePhotos in
                self.coverage(of: pagePhotos, preset: preset, style: style)
            }.map { $0.map { $0 + start } }
            start = end
        }
        return groups
    }

    private func analyzedLibrary(of book: Book) -> [PhotoID: AnalyzedPhoto] {
        Dictionary(uniqueKeysWithValues:
            PhotoAnalyzer.analyze(book.photoLibrary).map { ($0.id, $0) })
    }

    /// All providers' candidates, scored provider-blind, sorted best first.
    /// Sort key is (score desc, submission order asc) — a deterministic total
    /// order even when scores tie exactly.
    private func scoredCandidates(photos: [AnalyzedPhoto], context: LayoutContext,
                                  previousPage: Page?) -> [ScoredCandidate] {
        var scored: [ScoredCandidate] = []
        for provider in providers {
            for candidate in provider.candidates(forPhotoCount: photos.count,
                                                 photos: photos, context: context) {
                scored.append(ScoredCandidate(
                    candidate: candidate,
                    score: scorer.score(candidate, photos: photos,
                                        context: context, previousPage: previousPage)))
            }
        }
        return scored.enumerated()
            .sorted { a, b in
                if a.element.score != b.element.score { return a.element.score > b.element.score }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    /// Picks a family-diverse, de-duplicated option set for the strip: dedup by
    /// shape signature, then cap each family (justified 3, masonry 2, grid 2),
    /// preserving the incoming score order. Guarantees row + column + grid
    /// choices appear per count instead of the top-N-by-score crowding columns out.
    private static func diverseOptions(_ scored: [ScoredCandidate]) -> [LayoutCandidate] {
        let caps: [LayoutFamily: Int] = [.justified: 3, .masonry: 2, .grid: 2]
        // Dedup key includes family so that masonry/grid layouts are never dropped
        // for matching a justified layout's shape (identical-aspect photos produce
        // the same spatial boxes across providers; we still want both in the strip).
        var seen = Set<String>()
        var used: [LayoutFamily: Int] = [:]
        var out: [LayoutCandidate] = []
        for sc in scored {
            let c = sc.candidate
            let signature = "\(c.family)|\(LayoutScorer.shapeSignature(c.photoSlotFrames))"
            if seen.contains(signature) { continue }
            let cap = caps[c.family] ?? 2
            if used[c.family, default: 0] >= cap { continue }
            seen.insert(signature)
            used[c.family, default: 0] += 1
            out.append(c)
        }
        return out
    }

    private func makeStandardPage(photos: [AnalyzedPhoto], preset: PrintPreset,
                                  style: BookStyle, needsTextZone: Bool, seed: UInt64,
                                  previousPage: Page?,
                                  ids: inout DeterministicIDGenerator,
                                  pageEdgeStyle: EdgeStyle? = nil) -> Page {
        let effectiveEdgeStyle = pageEdgeStyle ?? style.edgeStyle
        let context = LayoutContext(pageSize: preset.trimSize, style: style,
                                    needsTextZone: needsTextZone, seed: seed,
                                    edgeStyle: effectiveEdgeStyle)
        let best = scoredCandidates(photos: photos, context: context,
                                    previousPage: previousPage).first?.candidate
            // Unreachable with the default providers (GenerativeProvider
            // always emits); guards a custom zero-provider engine.
            ?? LayoutCandidate(origin: .generated(GeneratedLayoutParams(seed: seed, boxes: [.full])),
                               photoSlotFrames: [.full], textSlotFrames: [])
        return makePage(from: best, photos: photos, ink: style.inkColorHex, ids: &ids)
    }

    /// ID consumption order is fixed (page, then photo slots, then text
    /// slots) — part of the byte-stability contract.
    private func makePage(from candidate: LayoutCandidate, photos: [AnalyzedPhoto], ink: String,
                          ids: inout DeterministicIDGenerator) -> Page {
        let pageID = ids.next()
        var photoSlots: [PhotoSlot] = []
        for (index, frame) in candidate.photoSlotFrames.enumerated() {
            photoSlots.append(PhotoSlot(id: ids.next(), frame: frame,
                                        photoID: index < photos.count ? photos[index].id : nil,
                                        crop: .full, isLocked: false))
        }
        var textSlots: [TextSlot] = []
        for frame in candidate.textSlotFrames {
            textSlots.append(TextSlot(id: ids.next(), frame: frame,
                                      text: StyledText(string: "", fontName: "",
                                                       pointSizeFactor: 0.04,
                                                       colorHex: ink, alignment: .center),
                                      isLocked: false))
        }
        return Page(id: pageID, role: .standard, origin: candidate.origin,
                    photoSlots: photoSlots, textSlots: textSlots, isLocked: false)
    }

    /// First 8 UUID bytes, big-endian — a stable per-page seed for
    /// `alternatives` that survives document save/load.
    static func stableSeed(for id: UUID) -> UInt64 {
        let bytes = id.uuid
        var seed: UInt64 = 0
        for byte in [bytes.0, bytes.1, bytes.2, bytes.3,
                     bytes.4, bytes.5, bytes.6, bytes.7] {
            seed = (seed << 8) | UInt64(byte)
        }
        return seed
    }
}

private extension LayoutCandidate {
    /// The same photos, with as many texts in the same part of the page.
    func looksLike(_ other: LayoutCandidate) -> Bool {
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }
        func area(_ frames: [NormRect]) -> [Double] {
            [frames.map(\.y).min() ?? 0, frames.map(\.maxY).max() ?? 0] + frames.flatMap { [$0.x, $0.width] }
        }
        let mine = area(textSlotFrames), others = area(other.textSlotFrames)
        return photoSlotFrames == other.photoSlotFrames && textRoles.contains(.caption) == other.textRoles.contains(.caption)
            && mine.count == others.count && zip(mine, others).allSatisfy(near)
    }
}
