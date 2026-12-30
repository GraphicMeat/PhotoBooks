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
        #expect(options.map(\.textRoles) == [[.body], [.title, .body]])
        #expect(options.allSatisfy { $0.photoSlotFrames.isEmpty })
        #expect(options[0].textSlotFrames[0].height > 0.7)
    }

    @Test(arguments: 1...8) func photosPackAroundTextWithoutOverlap(count: Int) {
        let book = book(photos: count)
        let options = layouts(book)
        // Text right, left, below, above, and an opener.
        #expect(options.count == 5)
        #expect(options.contains { $0.textRoles == [.title, .body] })
        for option in options {
            #expect(option.photoSlotFrames.count == count)
            #expect(option.textSlotFrames.count == option.textRoles.count)
            let frames = option.photoSlotFrames + option.textSlotFrames
            for (i, a) in frames.enumerated() {
                #expect(a.x >= 0.05 - 1e-9 && a.y >= 0.05 - 1e-9)
                #expect(a.x + a.width <= 0.95 + 1e-9 && a.y + a.height <= 0.95 + 1e-9)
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
        #expect(layouts(book(photos: 1, texts: [body("a"), body("b")])).map(\.textRoles)
                == [[.title, .body]])
        // Empty boxes hold nothing worth keeping.
        #expect(layouts(book(photos: 1, texts: [body("a"), body("")])).count == 5)
        #expect(layouts(book(photos: 0, texts: [body("a"), body("b"), body("c")])).isEmpty)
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

    @Test func bodyTextIsElevenPointsOnAnyBookSize() {
        for height in [5.0, 8, 12] {
            let style = TextRole.body.style(pageHeight: height)
            #expect(abs(style.pointSizeFactor * height * 72 - 11) < 1e-9)
        }
    }

    @Test(arguments: 1...8) func textAndPhotoEdgesLineUp(count: Int) throws {
        let options = layouts(book(photos: count))
        let page = NormRect.full.inset(by: 0.05), gap = 0.04
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        for (index, option) in options.enumerated() {
            let boxes = option.photoSlotFrames, text = option.textSlotFrames[0]
            let left = try #require(boxes.map(\.x).min()), top = try #require(boxes.map(\.y).min())
            let right = try #require(boxes.map { $0.x + $0.width }.max())
            let bottom = try #require(boxes.map { $0.y + $0.height }.max())
            switch index {
            case 0:     // text right of the photos
                #expect(near(left, page.x) && near(top, text.y) && near(text.x, right + gap))
            case 1:     // text left
                #expect(near(right, page.x + page.width) && near(top, text.y))
                #expect(near(text.x + text.width, left - gap))
            case 3:     // text above
                #expect(near(top, text.y + text.height + gap))
            default:    // text below, opener
                #expect(near(top, page.y) && near(text.y, bottom + gap))
            }
            if index >= 2 {
                // Same edges as the photos, unless those are too narrow to read under.
                #expect(near(text.x, left) && near(text.width, right - left)
                        || near(text.width, page.width) && right - left < page.width * 0.6)
            }
        }
    }
}
