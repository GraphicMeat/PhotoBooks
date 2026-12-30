import CoreGraphics
import Foundation
import PhotoBookCore
import Testing
@testable import PhotoBookRender

/// Renders pages into a BITMAP context (PDFPageRenderer draws into any
/// CGContext) and probes pixels — orientation and placement are verified
/// without parsing PDF content streams. The global flip means memory row 0
/// is the page's visual top, so probe coordinates are plain top-left coords.
@Suite struct PDFPageRendererTests {

    // MARK: bitmap harness

    private func renderToBitmap(page: Page, book: Book, size: Int = 504, inset: Int = 0,
                                store: any ImageStore, bleed: PageBleed = PageBleed()) async throws -> (data: [UInt8], bytesPerRow: Int) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: size, height: size,
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let renderer = PDFPageRenderer(book: book, maxDPI: 300)
        try await renderer.draw(page: page, in: context,
                                mediaSize: CGSize(width: size, height: size),
                                contentRect: CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset),
                                imageStore: store, bleed: bleed)
        let count = context.bytesPerRow * size
        let buffer = context.data!.bindMemory(to: UInt8.self, capacity: count)
        return (Array(UnsafeBufferPointer(start: buffer, count: count)), context.bytesPerRow)
    }

    private func pixel(_ bitmap: (data: [UInt8], bytesPerRow: Int), x: Int, yTop: Int)
        -> (r: UInt8, g: UInt8, b: UInt8) {
        let offset = yTop * bitmap.bytesPerRow + x * 4
        return (bitmap.data[offset], bitmap.data[offset + 1], bitmap.data[offset + 2])
    }

    // MARK: downsampler formulas (golden values)

    @Test func maxPixelSizeFormula() {
        // 252 × 252 pt = 3.5 × 3.5 in → 300 DPI: ceil(3.5 × 300) = 1050.
        #expect(PDFDownsampler.maxPixelSize(drawnPointSize: CGSize(width: 252, height: 252),
                                            maxDPI: 300) == 1050)
        // Digital 144 DPI: ceil(3.5 × 144) = 504.
        #expect(PDFDownsampler.maxPixelSize(drawnPointSize: CGSize(width: 252, height: 252),
                                            maxDPI: 144) == 504)
        // Longest side wins: 504 × 252 pt at 300 → ceil(7 × 300) = 2100.
        #expect(PDFDownsampler.maxPixelSize(drawnPointSize: CGSize(width: 504, height: 252),
                                            maxDPI: 300) == 2100)
    }

    @Test func downsampleCapsLongestSideAndKeepsAspect() {
        let image = ExportFixtures.solidImage(width: 1600, height: 800)
        let result = PDFDownsampler.downsample(image, maxPixelSize: 400)
        #expect(result.width == 400)
        #expect(result.height == 200)
    }

    @Test func downsampleNeverUpsamples() {
        let image = ExportFixtures.solidImage(width: 800, height: 800)
        let result = PDFDownsampler.downsample(image, maxPixelSize: 1050)
        #expect(result.width == 800)
        #expect(result.height == 800)
    }

    // MARK: placement + background (pixel probes)

    @Test func photoLandsOnSlotRectOverBackground() async throws {
        // Fixture page: 0.5×0.5 slot centered on a white page → at 504 px the
        // slot is (126,126,252,252). Center = photo red; outside = white.
        let book = ExportFixtures.book(standardCount: 20)
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book,
                                              store: ExportFixtures.store(for: book))
        let inside = pixel(bitmap, x: 252, yTop: 252)
        #expect(inside.r > 180 && inside.g < 90 && inside.b < 90)     // ~(204, 51, 51)
        let outside = pixel(bitmap, x: 60, yTop: 60)
        #expect(outside.r > 240 && outside.g > 240 && outside.b > 240) // white
        // Just outside the slot's left edge: still background.
        let leftOfSlot = pixel(bitmap, x: 120, yTop: 252)
        #expect(leftOfSlot.r > 240 && leftOfSlot.g > 240 && leftOfSlot.b > 240)
    }

    @Test func photoIsNotMirroredVertically() async throws {
        // Two-tone photo: TOP half green, BOTTOM half blue. After the global
        // flip + the local counter-flip the slot must show green on top —
        // a missing counter-flip would show blue (D4).
        var book = ExportFixtures.book(standardCount: 20)
        book.photoLibrary[1] = ExportFixtures.photoRef(1, pixelWidth: 400, pixelHeight: 400)
        let store = StubImageStore(images: [
            PhotoID(rawValue: "p1"): Self.twoToneImage(width: 400, height: 400)
        ])
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book, store: store)
        let upper = pixel(bitmap, x: 252, yTop: 140)    // inside slot, upper area
        #expect(upper.g > 150 && upper.b < 90, "slot top must be GREEN (image top)")
        let lower = pixel(bitmap, x: 252, yTop: 364)    // inside slot, lower area
        #expect(lower.b > 150 && lower.g < 90, "slot bottom must be BLUE (image bottom)")
    }

    @Test func textGlyphsAreNotMirroredVertically() async throws {
        // Orientation probe: a period's ink sits on the BASELINE — the
        // bottom of its line box. Mirrored glyphs would put the ink near the
        // top of the slot. Assert the ink's average row is below the slot's
        // vertical midline.
        var book = ExportFixtures.book(standardCount: 20)
        book.pages[1].photoSlots = []
        book.pages[1].textSlots = [TextSlot(
            id: ExportFixtures.uuid(3000),
            frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.1),   // (50.4, 50.4, 403.2, 50.4)
            text: StyledText(string: ".", fontName: "", pointSizeFactor: 0.05,
                             colorHex: "#000000", alignment: .center),
            isLocked: false)]
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book,
                                              store: ExportFixtures.store(for: book))
        var inkRows: [Int] = []
        for yTop in 50...101 {
            for x in 50...453 where pixel(bitmap, x: x, yTop: yTop).r < 100 {
                inkRows.append(yTop)
                break
            }
        }
        #expect(!inkRows.isEmpty, "the period must render ink inside the slot")
        let averageRow = Double(inkRows.reduce(0, +)) / Double(inkRows.count)
        #expect(averageRow > 75.6, "period ink must sit near the baseline (lower half), not mirrored to the top")
    }

    @Test func emptySlotDrawsTheScreenGrayWell() async throws {
        var book = ExportFixtures.book(standardCount: 20)
        book.pages[1].photoSlots[0].photoID = nil
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book,
                                              store: ExportFixtures.store(for: book))
        let inside = pixel(bitmap, x: 252, yTop: 252)
        #expect(inside.r > 200 && inside.r < 230)       // 0.85 gray ≈ 217
        #expect(inside.r == inside.g && inside.g == inside.b)
    }

    // MARK: spine color

    @Test func contrastingTextColorGoldens() {
        #expect(PDFExporter.contrastingTextColorHex(forBackground: "#FFFFFF") == "#000000")
        #expect(PDFExporter.contrastingTextColorHex(forBackground: "#102040") == "#FFFFFF")
        #expect(PDFExporter.contrastingTextColorHex(forBackground: "#FFD60A") == "#000000")
    }

    // MARK: helpers

    static func twoToneImage(width: Int, height: Int) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // CGContext drawing coords: y = 0 is the image's BOTTOM.
        context.setFillColor(CGColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))  // top half green
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))           // bottom half blue
        return context.makeImage()!
    }

    /// Body text starts at the top of its box in the PDF; a caption stays
    /// centered. Probed as the first and last inked rows of a full-page box.
    @Test func bodyTextStartsAtTheTopCaptionStaysCentered() async throws {
        func inkedRows(topAligned: Bool?) async throws -> [Int] {
            var book = ExportFixtures.book(standardCount: 1)
            book.pages[1].photoSlots = []
            book.pages[1].textSlots = [TextSlot(
                frame: .full, text: StyledText(string: "HHH", pointSizeFactor: 0.05),
                isTopAligned: topAligned)]
            let bitmap = try await renderToBitmap(page: book.pages[1], book: book,
                                                  store: ExportFixtures.store(for: book))
            return (0..<504).filter { y in
                stride(from: 0, to: 200, by: 1).contains { pixel(bitmap, x: $0, yTop: y).r < 100 }
            }
        }
        let body = try await inkedRows(topAligned: true)
        let caption = try await inkedRows(topAligned: nil)
        #expect(try #require(body.last) < 40)
        #expect(try #require(caption.first) > 230)
        #expect(try #require(caption.last) < 280)
    }

    /// A book with a contents page prints page numbers in the bottom margin.
    @Test func pageNumberPrintsOnlyWithAContentsPage() async throws {
        func hasInkInMargin(contents: Bool) async throws -> Bool {
            var book = ExportFixtures.book(standardCount: 2)
            book.pages[1].textSlots = [TextSlot(
                frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.2),
                text: StyledText(string: "", pointSizeFactor: 0.02),
                isTopAligned: true, isContents: contents)]
            book.pages[2].photoSlots = []
            let bitmap = try await renderToBitmap(page: book.pages[2], book: book,
                                                  store: ExportFixtures.store(for: book))
            return (479..<504).contains { y in
                (200..<304).contains { pixel(bitmap, x: $0, yTop: y).r < 128 }
            }
        }
        #expect(try await hasInkInMargin(contents: true))
        #expect(try await !hasInkInMargin(contents: false))
    }

    /// A photo at the paper's edge runs into the strip that is cut off, one
    /// inside the page doesn't, and neither crosses the fold.
    @Test func photosAtTheEdgeRunIntoTheBleed() async throws {
        var book = ExportFixtures.book(standardCount: 2)
        book.pages[1].photoSlots[0].frame = .full
        let store = ExportFixtures.store(for: book)
        func isPhoto(_ page: Page, x: Int, y: Int) async throws -> Bool {
            let bitmap = try await renderToBitmap(page: page, book: book, inset: 20, store: store, bleed: PageBleed(20, page: page))
            let color = pixel(bitmap, x: x, yTop: y)
            return color.r > 180 && color.g < 90
        }
        for (x, y) in [(2, 250), (501, 250), (250, 2), (250, 501), (2, 2)] {
            #expect(try await isPhoto(book.pages[1], x: x, y: y), "\(x),\(y)")
        }
        #expect(try await !isPhoto(book.pages[2], x: 2, y: 250))
        var left = book.pages[1]
        left.half = .left
        #expect(try await isPhoto(left, x: 2, y: 250))
        #expect(try await !isPhoto(left, x: 495, y: 250))       // the photo ends here
        left.photoSlots[0].crop = NormRect(x: 0, y: 0, width: 0.5, height: 1)
        #expect(try await isPhoto(left, x: 495, y: 250))        // goes on over the fold
    }

    @Test func framedTextStandsOnWhiteOverAPhoto() async throws {
        var book = ExportFixtures.book(standardCount: 1)
        book.pages[1].photoSlots[0].frame = .full
        book.pages[1].textSlots = [TextSlot(frame: NormRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                            text: StyledText(string: "", pointSizeFactor: 0.03), isBoxed: true)]
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book, store: ExportFixtures.store(for: book))
        #expect(pixel(bitmap, x: 252, yTop: 252).g > 240)       // box
        #expect(pixel(bitmap, x: 127, yTop: 252).r < 80)        // frame
        let outside = pixel(bitmap, x: 60, yTop: 60)
        #expect(outside.r > 180 && outside.g < 90)              // photo
    }

    /// A cover without a photo shows its own color; other empty slots stay gray.
    @Test func coverInAColorNeedsNoPhoto() async throws {
        var book = ExportFixtures.book(standardCount: 1)
        book.pages[0].photoSlots[0].photoID = nil
        book.pages[0].textSlots = []
        let store = ExportFixtures.store(for: book)
        let gray = pixel(try await renderToBitmap(page: book.pages[0], book: book, store: store), x: 252, yTop: 252)
        #expect(gray.r == gray.g && gray.r < 230)
        book.pages[0].backgroundColorHex = "#FF0000"
        let red = pixel(try await renderToBitmap(page: book.pages[0], book: book, store: store), x: 252, yTop: 252)
        #expect(red.r > 230 && red.g < 60)
        #expect(book.backgroundHex(of: Page(role: .backCover, origin: .template(id: "back"))) == "#FF0000")
    }

    @Test func photosAreCompressedUnlessSeeThrough() {
        #expect(PDFDownsampler.compressed(ExportFixtures.solidImage(width: 40, height: 40), quality: 0.9).utType == "public.jpeg" as CFString)
        let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let clear = context.makeImage()!
        #expect(PDFDownsampler.compressed(clear, quality: 0.9) === clear)
    }

    /// Text is cut where the PDF would cut it, at a word.
    @Test func fittingLengthEndsAtAWordAndRunsToTheEndOfShortText() {
        let trim = SizeInches(width: 5, height: 5)
        var slot = TextSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.8, height: 0.3),
                            text: StyledText(string: "Short.\n\n", pointSizeFactor: 0.03), isTopAligned: true)
        #expect(TextMeasure.fittingLength(of: slot, trimSize: trim, style: .standard) == 8)
        slot.text.string = Array(repeating: "fairground", count: 300).joined(separator: " ")
        let count = TextMeasure.fittingLength(of: slot, trimSize: trim, style: .standard)
        #expect(count > 100 && count < 3000 && count % 11 == 0)
        slot.text.string = String(slot.text.string.prefix(count))
        #expect(!Preflight.textOverflows(slot, trimSize: trim, style: .standard))
    }

    @Test func footerReadsOnAPageInItsOwnColor() {
        var book = ExportFixtures.book(standardCount: 2)
        book.style.footer = FooterStyle()
        book.style.textStyles = ["footer": TextStyle(pointSizeFactor: 0.02, colorHex: "#CC0000")]
        #expect(book.printedPageNumber(on: book.pages[1])?.text.colorHex == "#CC0000")
        book.pages[1].backgroundColorHex = "#CC0000"
        #expect(book.printedPageNumber(on: book.pages[1])?.text.colorHex != "#CC0000")
    }

    @Test func leadInIsTheCapitalsAtTheStart() {
        #expect(PDFText.leadIn(of: "OPPOSITE Gende et") == 8)
        #expect(PDFText.leadIn(of: "RIGHT FROM TOP Gende") == 14)
        #expect(PDFText.leadIn(of: "A ride") == 0)
        #expect(PDFText.leadIn(of: "Gende ET") == 0)
        #expect(PDFText.leadIn(of: "1. First") == 0)
        #expect(PDFText.leadIn(of: "") == 0)
    }

    /// "1 ........ WALTZER": dots run between number and name, and to the end
    /// of the column where there is no name.
    @Test(arguments: [(true, "FAIR"), (true, ""), (false, "FAIR")])
    func footerHasADottedLine(dotted: Bool, name: String) async throws {
        var book = ExportFixtures.book(standardCount: 2)
        book.title = name
        book.pages[1].photoSlots = []
        book.style.footer = FooterStyle(isDotted: dotted)
        book.style.textStyles = ["footer": TextStyle(fontName: "Helvetica", pointSizeFactor: 0.02, colorHex: "#FF0000")]
        let bitmap = try await renderToBitmap(page: book.pages[1], book: book, store: ExportFixtures.store(for: book))
        func ink(_ columns: Range<Int>) -> Bool {
            (479..<504).contains { y in columns.contains { let c = pixel(bitmap, x: $0, yTop: y); return c.r > 200 && c.g < 240 } }
        }
        #expect(ink(63..<75))                       // number, column starts at 1/8
        #expect(ink(200..<300) == dotted)
        #expect(ink(425..<440))
    }
}
