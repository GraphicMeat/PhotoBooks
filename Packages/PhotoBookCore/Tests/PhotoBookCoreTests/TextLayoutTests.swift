import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct TextLayoutTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-standard-landscape")!

    private func book(photos count: Int, texts: [TextSlot] = [], locked: Bool = false) -> Book {
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.photoLibrary = (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "p\($0)"), source: .file(bookmark: Data()),
                     pixelWidth: $0.isMultiple(of: 2) ? 3000 : 2000,
                     pixelHeight: $0.isMultiple(of: 2) ? 2000 : 3000)
        }
        book.pages = [Page(origin: .template(id: "x"),
                           photoSlots: book.photoLibrary.map { PhotoSlot(frame: .full, photoID: $0.id) },
                           textSlots: texts, isLocked: locked)]
        return book
    }

    private func layouts(_ book: Book) -> [LayoutCandidate] {
        engine.textLayouts(for: book.pages[0].id, in: book, preset: preset)
    }

    private func body(_ string: String) -> TextSlot {
        TextSlot(frame: .full, text: StyledText(string: string, pointSizeFactor: 0.02),
                 isLocked: true, isTopAligned: true)
    }

    @Test func pageWithoutPhotosOffersFullTextAndChapterOpener() {
        let options = layouts(book(photos: 0))
        #expect(options.map(\.textRoles) == [[.body], [.title, .body], [.caption, .caption]])
        #expect(options.allSatisfy { $0.photoSlotFrames.isEmpty })
        #expect(options[0].textSlotFrames[0].height > 0.7)
        // About 70 letters a line, on any book.
        #expect(abs(options[0].textSlotFrames[0].width * preset.trimSize.width - 5.25) < 1e-9)
    }

    @Test(arguments: 1...8) func photosPackAroundTextWithoutOverlap(count: Int) {
        let book = book(photos: count)
        let options = layouts(book)
        // A choice of masonry styles, some with a title.
        #expect(options.count >= (count == 1 ? 6 : 8))
        #expect(options.contains { $0.textRoles == [.title, .body] })
        for option in options {
            #expect(option.photoSlotFrames.count == count)
            #expect(option.textSlotFrames.count == option.textRoles.count)
            let frames = option.photoSlotFrames + option.textSlotFrames
            for (i, a) in frames.enumerated() {
                // 8% of the shorter side, 0.64 in here, all around.
                #expect(min(a.x, 1 - a.maxX) * preset.trimSize.width >= 0.64 - 1e-9)
                #expect(min(a.y, 1 - a.maxY) * preset.trimSize.height >= 0.64 - 1e-9)
                for b in frames[(i + 1)...] {
                    let apart = a.x + a.width <= b.x + 1e-9 || b.x + b.width <= a.x + 1e-9
                        || a.y + a.height <= b.y + 1e-9 || b.y + b.height <= a.y + 1e-9
                    #expect(apart)
                }
            }
            // Zero crop: every slot keeps its photo's own shape.
            for (frame, ref) in zip(option.photoSlotFrames, book.photoLibrary) {
                let shown = frame.width / frame.height * preset.trimSize.aspectRatio
                #expect(abs(shown - ref.aspectRatio) < 1e-6)
            }
        }
    }

    @Test func neverOffersALayoutThatWouldDropWrittenText() {
        let options = layouts(book(photos: 1, texts: [body("a"), body("b")]))
        #expect(!options.isEmpty && options.allSatisfy { $0.textRoles == [.title, .body] || $0.textRoles == [.body, .body] })
        // Empty boxes hold nothing worth keeping.
        #expect(layouts(book(photos: 1, texts: [body("a"), body("")])).contains { $0.textRoles == [.body] })
        #expect(layouts(book(photos: 0, texts: [body("a"), body("b"), body("c")])).allSatisfy { $0.textRoles.count == 3 })
    }

    @Test func coversSpreadsAndLockedPagesGetNone() {
        #expect(layouts(book(photos: 1, locked: true)).isEmpty)
        var cover = book(photos: 1)
        cover.pages[0].role = .cover
        #expect(layouts(cover).isEmpty)
        var spread = book(photos: 1)
        spread.pages[0].spreadID = UUID()
        #expect(layouts(spread).isEmpty)
    }

    @Test func engineLeavesTextLayoutsAloneEvenWhenUnlocked() {
        var text = body("A long chapter")
        text.isLocked = false
        let book = book(photos: 2, texts: [text])
        let id = book.pages[0].id
        #expect(engine.reshuffle(book, scope: .book, preset: preset, seed: 1) == book)
        #expect(engine.repaginateBook(book, preset: preset, seed: 1) == book)
        #expect(engine.edgeStyleCandidate(for: id, in: book, edgeStyle: .tiled, preset: preset) == nil)
        #expect(engine.alternatives(for: id, in: book, preset: preset, limit: 8).isEmpty)
    }

    @Test func bodyTextIsTwelvePointsOnAnyBookSize() {
        for height in [5.0, 8, 12] {
            let style = TextRole.body.style(pageHeight: height)
            #expect(abs(style.pointSizeFactor * height * 72 - 12) < 1e-9)
        }
    }

    /// Masonry without ragged ends: each edge of each box is on the outline of
    /// the whole, or one gap away from a neighbor.
    @Test(arguments: 1...8) func everyEdgeIsFlush(count: Int) throws {
        // The same gap in inches across and down.
        let gapX = 0.02 / preset.trimSize.aspectRatio, gapY = 0.02
        let shapes = book(photos: count).photoLibrary.map(\.aspectRatio)
        for tile in TextTiles.arrangements(aspects: shapes, page: NormRect.full.inset(by: 0.05),
                                           pageAspect: preset.trimSize.aspectRatio, gutter: 0.02, limit: 10) {
            let boxes = tile.photos, text = tile.text, all = boxes + [text]
            let left = all.map(\.x).min()!, right = all.map(\.maxX).max()!
            let top = all.map(\.y).min()!, bottom = all.map(\.maxY).max()!
            for box in all {
                func meets(_ edge: Double, _ outline: Double, _ gap: Double, _ neighbors: (NormRect) -> Double?) -> Bool {
                    abs(edge - outline) < 1e-9 || all.contains { other in
                        // Up to twice the gap next to the text.
                        let gaps = box == text || other == text ? [gap, 2 * gap] : [gap]
                        return neighbors(other).map { space in gaps.contains { abs(space - $0) < 1e-9 } } ?? false
                    }
                }
                #expect(meets(box.x, left, gapX) { $0.y < box.maxY && $0.maxY > box.y ? box.x - $0.maxX : nil })
                #expect(meets(box.maxX, right, gapX) { $0.y < box.maxY && $0.maxY > box.y ? $0.x - box.maxX : nil })
                #expect(meets(box.y, top, gapY) { $0.x < box.maxX && $0.maxX > box.x ? box.y - $0.maxY : nil })
                #expect(meets(box.maxY, bottom, gapY) { $0.x < box.maxX && $0.maxX > box.x ? $0.y - box.maxY : nil })
            }
        }
    }

    @Test func textSitsInManyPlacesAmongManyPhotos() {
        let texts = layouts(book(photos: 5)).filter { $0.textRoles == [.body] }.map { $0.textSlotFrames[0] }
        #expect(texts.contains { $0.x > 0.09 })
        #expect(texts.contains { $0.maxX < 0.91 })
        #expect(texts.contains { $0.y > 0.09 })
        #expect(texts.contains { $0.maxY < 0.91 })
        for text in texts { #expect(text.width >= 0.84 * 0.26 && text.height >= 0.84 * 0.26) }
    }

    @Test func anyMixOfPhotosGetsALayout() {
        let page = NormRect.full.inset(by: 0.05)
        var random = SplitMix64(seed: 3)
        for count in Array(1...8) + [12, 24] {
            for pageAspect in [0.77, 1, 1.25] {
                let shapes = (0..<count).map { _ in [0.4, 0.67, 0.75, 1, 1.33, 1.5, 1.78, 3][Int(random.next() % 8)] }
                #expect(!TextTiles.arrangements(aspects: shapes, page: page, pageAspect: pageAspect,
                                                gutter: 0.02, limit: 10).isEmpty, "\(shapes) on \(pageAspect)")
            }
        }
        for shape in [0.3, 0.4, 0.8, 1, 1.25, 2, 3, 5] {
            for pageAspect in [0.77, 1, 1.25] {
                #expect(!TextTiles.arrangements(aspects: [shape], page: page, pageAspect: pageAspect,
                                                gutter: 0.02, limit: 10).isEmpty, "\(shape) on \(pageAspect)")
            }
        }
    }

    @Test func textUnderAPhotoSharesItsEdges() {
        // Landscape photo top left, portrait photo down the right side.
        let shared = layouts(book(photos: 2)).contains { option in
            let photo = option.photoSlotFrames[0], text = option.textSlotFrames[0]
            return text.y > photo.maxY && abs(text.x - photo.x) < 1e-9 && abs(text.maxX - photo.maxX) < 1e-9
                && option.photoSlotFrames[1].x > photo.maxX
        }
        #expect(shared)
    }

    @Test(arguments: 1...8) func noPhotoIsTiny(count: Int) {
        for option in layouts(book(photos: count)) {
            let areas = option.photoSlotFrames.map { $0.width * $0.height }
            #expect(areas.min()! >= 0.25 * areas.reduce(0, +) / Double(count))
        }
    }

    @Test(arguments: [5.0, 8, 12]) func titleBoxHoldsTwoLinesAboveTheText(height: Double) {
        let size = SizeInches(width: height, height: height)
        let options = TextLayouts.candidates(aspects: [0.67], pageSize: size, style: .standard, seed: 1, texts: 1)
            + [TextLayouts.opener(style: .standard, pageSize: size, seed: 1),
               TextLayouts.contents(style: .standard, pageSize: size, chapters: 24)]
        for option in options where option.textRoles == [.title, .body] {
            let title = option.textSlotFrames[0], body = option.textSlotFrames[1]
            #expect(abs(title.height * height * 72 - 55) < 1e-6 || title.height < 55 / (height * 72))
            #expect(abs(body.y - title.maxY - 0.02) < 1e-9 && body.x == title.x && body.height > title.height)
        }
    }

    @Test func pageWithTitleAndTextKeepsItsChoiceOfStyles() {
        var title = body("Rides")
        title.isTitle = true
        let options = layouts(book(photos: 5, texts: [title, body("Story")]))
        #expect(options.count >= 8 && options.allSatisfy { $0.textRoles == [.title, .body] })
        // One photo: the quiet pages too.
        #expect(layouts(book(photos: 1, texts: [title, body("Story")]))[0].photoSlotFrames[0].height > 0.5)
    }

    /// The text starts right under its title, however many lines that takes.
    @Test func textMovesUpUnderAShortTitleAndDownUnderALongOne() throws {
        let points = 28 / (preset.trimSize.height * 72)
        func page(_ title: String) throws -> Page {
            let layout = TextLayouts.opener(style: .standard, pageSize: preset.trimSize, seed: 1)
            var page = Page(origin: layout.origin, textSlots: [
                TextSlot(frame: layout.textSlotFrames[0], text: StyledText(string: title, pointSizeFactor: points),
                         isTopAligned: true, isTitle: true),
                TextSlot(frame: layout.textSlotFrames[1], text: StyledText(string: "", pointSizeFactor: points),
                         isTopAligned: true)])
            page.fitTitle(pageSize: preset.trimSize)
            return page
        }
        let short = try page("Rides"), long = try page("Painted horses and other rides of the northern fairs, 1890 to 1914")
        for page in [short, long] {
            #expect(abs(page.textSlots[1].frame.y - page.textSlots[0].frame.maxY - 0.02) < 1e-9)
            #expect(abs(page.textSlots[1].frame.maxY - 0.9) < 1e-9)
        }
        #expect(short.textSlots[0].frame.height < 1.6 * points)
        #expect(long.textSlots[0].frame.height > 2.2 * points)

        // Capitals run wider: one word a line in a column of 2.4 in.
        var narrow = try page("WILD MOUNTAIN SUMMER")
        for i in 0...1 { narrow.textSlots[i].frame.width = 0.24 }
        narrow.fitTitle(pageSize: preset.trimSize)
        #expect(narrow.textSlots[0].frame.height > 3.4 * points)

        // A text box somewhere else on the page stays where it is.
        var moved = short
        moved.textSlots[1].frame.x += 0.1
        let before = moved
        moved.fitTitle(pageSize: preset.trimSize)
        #expect(moved == before)
    }

    /// One to three photos also come the quiet way: photos first, a few lines
    /// under them, and white space around.
    @Test(arguments: 1...3) func fewPhotosOfferQuietPages(count: Int) throws {
        let quiet = layouts(book(photos: count)).prefix(2)
        for option in quiet {
            let photos = option.photoSlotFrames, text = option.textSlotFrames[0]
            #expect(option.textRoles == [.body])
            #expect(abs(text.x - photos[0].x) < 1e-9)                       // same left edge
            #expect(text.maxX <= photos.map(\.maxX).max()! + 1e-9)
            #expect(photos.allSatisfy { $0.maxY < text.y && abs($0.height - photos[0].height) < 1e-9 })
            #expect(text.height * preset.trimSize.height > 1.2)             // four lines and more
            #expect(text.width * preset.trimSize.width <= 5.25 + 1e-9)
        }
        let (large, small) = (quiet[0].photoSlotFrames[0], quiet[1].photoSlotFrames[0])
        #expect(large.height > small.height && small.y > 0.1)
    }

    /// Every written text gets a box, however many there are.
    @Test(arguments: [2, 3, 4, 6], [0, 1, 3]) func severalTextsHaveLayouts(texts: Int, photos: Int) {
        let written = (0..<texts).map { i in
            TextSlot(frame: .full, text: StyledText(string: String(repeating: "word ", count: 5 + 40 * (i % 2)), pointSizeFactor: 0.02), isLocked: true)
        }
        let options = layouts(book(photos: photos, texts: written))
        #expect(options.count >= (photos == 0 ? 4 : 3), "\(options.count)")
        for option in options {
            #expect(option.textRoles.count >= texts)
            #expect(option.textSlotFrames.allSatisfy { $0.width * preset.trimSize.width > 1 && $0.height * preset.trimSize.height > 0.3 })
            let frames = option.photoSlotFrames + option.textSlotFrames
            for (i, a) in frames.enumerated() {
                #expect(a.x >= 0.05 && a.y >= 0.05 && a.maxX <= 0.95 + 1e-9 && a.maxY <= 0.95 + 1e-9)
                for b in frames[(i + 1)...] {
                    #expect(a.maxX <= b.x + 1e-9 || b.maxX <= a.x + 1e-9 || a.maxY <= b.y + 1e-9 || b.maxY <= a.y + 1e-9, "\(option.textRoles) \(option.photoSlotFrames) \(option.textSlotFrames)")
                }
            }
        }
    }

    /// The first of two texts as a title, or not: the pages look the same, so
    /// only the kind that suits the texts is offered.
    @Test(arguments: [TextRole.caption, .heading, .title, nil]) func noLayoutComesTwice(role: TextRole?) {
        var first = TextSlot(frame: .full, text: StyledText(string: "A note about the road", pointSizeFactor: 0.015),
                             isLocked: true, isTopAligned: role == nil ? nil : true)
        if role == .title { first.isTitle = true } else { first.role = role }
        let long = body(String(repeating: "On a straight road you can see your own future. ", count: 20))
        /// Photos, and where the texts are as a whole.
        func looks(_ layout: LayoutCandidate) -> [Double] {
            let all = layout.textSlotFrames
            return (layout.photoSlotFrames.flatMap { [$0.x, $0.y, $0.width, $0.height] } + all.map(\.x)
                + [all.map(\.y).min()!, all.map(\.maxY).max()!]).map { ($0 * 100).rounded() }
        }
        for count in 0...3 {
            let options = layouts(book(photos: count, texts: [first, long]))
            #expect(options.count >= (count == 0 ? 1 : 3))
            #expect(Set(options.map(looks)).count == options.count)
            if role == .caption, count == 1 { #expect(options.contains { $0.textRoles == [.body, .body] }) }
        }
        // A larger text without a style reads as a title.
        first.role = nil
        first.isTopAligned = nil
        first.text.pointSizeFactor = 0.05
        #expect(layouts(book(photos: 1, texts: [first, long])).allSatisfy { $0.textRoles != [.body, .body] })
    }
}
