import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct TextFitTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-standard-landscape")!

    /// A stand-in for Core Text: letters half an em wide, in full lines.
    private func height(_ slot: TextSlot, _ width: Double) -> Double {
        let points = slot.text.pointSizeFactor * preset.trimSize.height * 72
        let perLine = (width * preset.trimSize.width * 72 / (points * 0.45)).rounded(.down)
        let lines = (Double(slot.text.string.count) / max(1, perLine)).rounded(.up)
        return lines * points * 1.4 / (preset.trimSize.height * 72)
    }

    private func points(_ page: Page) -> Double {
        page.textSlots.last!.text.pointSizeFactor * preset.trimSize.height * 72
    }

    /// A page laid out for no text in particular, then given `letters` of it.
    private func page(photos count: Int, letters: Int, style: Int = 0) -> Book {
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.photoLibrary = (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "p\($0)"), source: .file(bookmark: Data()),
                     pixelWidth: $0.isMultiple(of: 2) ? 3000 : 2000,
                     pixelHeight: $0.isMultiple(of: 2) ? 2000 : 3000)
        }
        book.pages = [Page(origin: .template(id: "x"),
                           photoSlots: book.photoLibrary.map { PhotoSlot(frame: .full, photoID: $0.id) })]
        let layout = engine.textLayouts(for: book.pages[0].id, in: book, preset: preset)
            .filter { $0.textRoles == [.body] }[style]
        for i in 0..<count { book.pages[0].photoSlots[i].frame = layout.photoSlotFrames[i] }
        book.pages[0].textSlots = [TextSlot(
            frame: layout.textSlotFrames[0],
            text: StyledText(string: String(repeating: "a", count: letters),
                             style: TextRole.body.style(pageHeight: preset.trimSize.height)),
            isLocked: true, isTopAligned: true)]
        return book
    }

    private func refit(_ book: Book) -> LayoutCandidate? {
        engine.refitLayout(for: book.pages[0].id, in: book, preset: preset, height: height)
    }

    @Test(arguments: 1...6) func photosMakeRoomForLongText(count: Int) throws {
        for style in 0..<4 {
            let book = page(photos: count, letters: 1500, style: style)
            let old = book.pages[0].textSlots[0]
            guard height(old, old.frame.width) > old.frame.height * 1.5 else { continue }
            let layout = try #require(refit(book))
            let body = layout.textSlotFrames[0]
            // Down to 10 points the size takes up the last bit.
            #expect(height(old, body.width) <= body.height * 1.44)
            #expect(body.width * body.height > old.frame.width * old.frame.height)
            for (ref, box) in zip(book.photoLibrary, layout.photoSlotFrames) {
                #expect(abs(box.width * preset.trimSize.width / (box.height * preset.trimSize.height) - ref.aspectRatio) < 1e-6)
            }
        }
    }

    @Test func photosGrowWhenThereIsLittleText() throws {
        func area(_ frames: [NormRect]) -> Double { frames.map { $0.width * $0.height }.reduce(0, +) }
        let long = page(photos: 3, letters: 1500, style: 2)
        var book = long
        let roomy = try #require(engine.textLayouts(for: book.pages[0].id, in: book, preset: preset, height: height)
            .filter { $0.textRoles == [.body] }.min { area($0.photoSlotFrames) < area($1.photoSlotFrames) })
        for i in 0..<3 { book.pages[0].photoSlots[i].frame = roomy.photoSlotFrames[i] }
        book.pages[0].textSlots[0].frame = roomy.textSlotFrames[0]
        book.pages[0].textSlots[0].text.string = "A few words."
        let layout = try #require(refit(book))
        #expect(area(layout.photoSlotFrames) > area(roomy.photoSlotFrames))
    }

    @Test func aPageThatFitsStaysAsItIs() throws {
        var book = page(photos: 3, letters: 900)
        if let layout = refit(book) {
            for i in 0..<3 { book.pages[0].photoSlots[i].frame = layout.photoSlotFrames[i] }
            book.pages[0].textSlots[0].frame = layout.textSlotFrames[0]
        }
        #expect(refit(book) == nil)
    }

    @Test func handMadePagesKeepTheirPhotos() {
        let long = page(photos: 3, letters: 1500)
        #expect(refit(long) != nil)
        var book = long; book.pages[0].photoSlots[0].isLocked = true
        #expect(refit(book) == nil)
        book = long; book.pages[0].fitsText = false
        #expect(refit(book) == nil)
        book = long; book.pages[0].isLocked = true
        #expect(refit(book) == nil)
        // A caption the user placed would be in the way.
        book = long; book.pages[0].textSlots.append(TextSlot(frame: .full, text: StyledText(string: "x", pointSizeFactor: 0.05)))
        #expect(refit(book) == nil)
        book = long; book.pages[0].textSlots[0].text.string = ""
        #expect(refit(book) == nil)
    }

    @Test(arguments: 1...6) func offeredStylesFitTheWrittenText(count: Int) {
        let book = page(photos: count, letters: 1200)
        let options = engine.textLayouts(for: book.pages[0].id, in: book, preset: preset, height: height)
        #expect(options.count >= 2)
        for option in options {
            let body = option.textSlotFrames[option.textRoles.firstIndex(of: .body)!]
            #expect(height(book.pages[0].textSlots[0], body.width) <= body.height * 1.44)
        }
    }

    /// From a line to a full page of text: nothing cut, and no photo ends up a
    /// thumbnail.
    @Test(arguments: [1, 2, 3, 4, 6]) func photosStayPhotosAtAnyLength(count: Int) {
        for style in 0..<5 {
            for letters in stride(from: 200, through: 1400, by: 200) {
                var book = page(photos: count, letters: letters, style: style)
                func smallest(_ frames: [NormRect]) -> Double { frames.map { $0.width * $0.height }.min()! }
                let before = smallest(book.pages[0].photoSlots.map(\.frame))
                if let layout = refit(book) {
                    #expect(smallest(layout.photoSlotFrames) >= min(before, 0.03) - 1e-9)
                    book.pages[0].textSlots[0].frame = layout.textSlotFrames[0]
                }
                book.pages[0].fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
                let text = book.pages[0].textSlots[0]
                #expect(height(text, text.frame.width) <= text.frame.height + 1e-9)
            }
        }
    }

    /// Text under a row of photos uses the page below it before it shrinks.
    @Test(arguments: [750, 800, 900]) func textUnderPhotosTakesTheSpaceBelow(letters: Int) throws {
        var book = page(photos: 3, letters: letters)
        let old = book.pages[0].textSlots[0]
        try #require(height(old, old.frame.width) > old.frame.height)
        let layout = try #require(refit(book))
        book.pages[0].textSlots[0].frame = layout.textSlotFrames[0]
        book.pages[0].fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
        #expect(points(book.pages[0]) >= 12 - 1e-6)
    }

    @Test func sizeTakesUpTheLastBit() {
        func fitted(_ fill: Double) -> Double {
            var page = page(photos: 0, letters: 1500).pages[0]
            let needed = height(page.textSlots[0], page.textSlots[0].frame.width)
            page.textSlots[0].frame.height = needed / fill
            page.fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
            return points(page)
        }
        #expect(abs(fitted(0.95) - 12) < 0.6)
        #expect(fitted(1.2) < 12 && fitted(1.2) >= 10)
        #expect(abs(fitted(3) - 10) < 1e-6)        // never tiny: the page warns instead
        #expect(fitted(0.8) > 12 && fitted(0.8) <= 14)
        #expect(abs(fitted(0.3) - 12) < 1e-6)      // short text is not blown up
    }

    @Test func contentsAndHandSizedTextKeepTheirSize() {
        var page = page(photos: 0, letters: 9000).pages[0]
        page.textSlots[0].isContents = true
        let before = page
        page.fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
        #expect(page == before)
        page.textSlots[0].isContents = nil
        page.fitsText = false
        page.fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
        #expect(points(page) == points(before))
    }

    @Test func nothingFollowsTheTextOfAPageWithALockedText() throws {
        var page = Page(origin: .template(id: "x"), textSlots: [
            TextSlot(frame: .full, text: StyledText(string: "A few words", pointSizeFactor: 0.09), isTopAligned: true)])
        let json = String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
        #expect(!json.contains("isUserLocked"))
        page.textSlots[0].isUserLocked = true
        #expect(try JSONDecoder().decode(Page.self, from: JSONEncoder().encode(page)) == page)
        let before = page
        page.fitTextSize(pageSize: preset.trimSize, style: .standard, height: height)
        #expect(page == before)

        // A longer title doesn't push a locked text down.
        page.textSlots[0].frame = NormRect(x: 0.1, y: 0.2, width: 0.8, height: 0.7)
        page.textSlots.insert(TextSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.09),
                                       text: StyledText(string: "A title much too long for only one line", pointSizeFactor: 0.08),
                                       isTopAligned: true, isTitle: true), at: 0)
        let titled = page
        page.fitTitle(pageSize: preset.trimSize)
        #expect(page == titled)
        page.textSlots[1].isUserLocked = nil
        page.fitTitle(pageSize: preset.trimSize)
        #expect(page.textSlots[1].frame.y > 0.2)
    }

    @Test func fitsTextSurvivesSavingAndOldBooksHaveIt() throws {
        var page = Page(origin: .template(id: "x"))
        #expect(!String(decoding: try JSONEncoder().encode(page), as: UTF8.self).contains("fitsText"))
        page.fitsText = false
        #expect(try JSONDecoder().decode(Page.self, from: JSONEncoder().encode(page)) == page)
    }
}
