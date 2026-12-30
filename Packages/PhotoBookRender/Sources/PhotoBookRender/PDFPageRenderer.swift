import CoreGraphics
import Foundation
import ImageIO
import PhotoBookCore

/// Print-resolution downsampling (D3): the exporter never embeds more pixels
/// than the placement can use. Input is the already-decoded `CGImage` from
/// `ImageStore`, so downsampling is a CGContext redraw (which also converts
/// to sRGB in the same pass) rather than a CGImageSource round-trip through
/// re-encoded data.
enum PDFDownsampler {

    /// Pixel budget for an image drawn at `drawnPointSize` (PDF points,
    /// 72/inch) embedded at up to `maxDPI`:
    ///     longest drawn side in inches × maxDPI, rounded UP.
    /// Worked: a 3.5 × 3.5 in placement (252 × 252 pt) at 300 DPI →
    /// ceil(3.5 × 300) = 1050 px.
    static func maxPixelSize(drawnPointSize: CGSize, maxDPI: Double) -> Int {
        let longestInches = max(drawnPointSize.width, drawnPointSize.height) / PDFExporter.pointsPerInch
        let target = longestInches * maxDPI
        guard target.isFinite, target >= 1 else { return 1 }
        return Int(target.rounded(.up))
    }

    /// Scales `image` down so its longest side is at most `maxPixelSize`.
    /// Never upsamples; output is tagged sRGB. Falls back to the original
    /// image if a context cannot be made (never fails the export over it).
    static func downsample(_ image: CGImage, maxPixelSize: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxPixelSize, maxPixelSize >= 1 else { return image }
        let scale = Double(maxPixelSize) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// The image as a JPEG, which a PDF stores as is; any other image goes in
    /// lossless and takes many times the space. Falls back to the original,
    /// also where it is see-through, which a JPEG can't be.
    static func compressed(_ image: CGImage, quality: Double) -> CGImage {
        guard isOpaque(image) else { return image }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) else { return image }
        return jpeg
    }

    private static func isOpaque(_ image: CGImage) -> Bool {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return true }
        let (width, height) = (image.width, image.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return false }
        // 250: resampling leaves some rounding.
        return UnsafeRawBufferPointer(start: data, count: width * height).allSatisfy { $0 > 250 }
    }
}

/// The strip around a printed page that gets cut off, in points. A photo that
/// touches such an edge runs on through it, so no paper shows after the cut.
struct PageBleed {
    var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
    /// The same at the fold of a two-page photo. There the photo shows more of
    /// its other half and isn't enlarged, so the halves still meet.
    var foldLeft = 0.0, foldRight = 0.0

    init(_ points: Double = 0, page: Page? = nil) {
        (left, right, top, bottom) = (points, points, points, points)
        if page?.half == .left { (right, foldRight) = (0, points) }
        if page?.half == .right { (left, foldLeft) = (0, points) }
    }

    /// `slot` grown over the edges it touches; `image` is enlarged to match,
    /// from the edges that stay put.
    func extend(_ slot: CGRect, frame: NormRect, image: inout CGRect) -> CGRect {
        let edge = 1e-6
        let left = frame.x < edge ? left : 0, right = frame.maxX > 1 - edge ? right : 0
        let top = frame.y < edge ? top : 0, bottom = frame.maxY > 1 - edge ? bottom : 0
        let foldLeft = frame.x < edge ? foldLeft : 0, foldRight = frame.maxX > 1 - edge ? foldRight : 0
        func folded(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - foldLeft, y: rect.minY, width: rect.width + foldLeft + foldRight, height: rect.height)
        }
        guard left + right + top + bottom > 0, slot.width > 0, slot.height > 0 else { return folded(slot) }
        let grown = CGRect(x: slot.minX - left, y: slot.minY - top,
                           width: slot.width + left + right, height: slot.height + top + bottom)
        let scale = max(grown.width / slot.width, grown.height / slot.height)
        func anchor(_ low: Double, _ high: Double, _ min: Double, _ max: Double) -> Double {
            low > 0 && high > 0 || low + high == 0 ? (min + max) / 2 : low > 0 ? max : min
        }
        let x = anchor(left, right, slot.minX, slot.maxX), y = anchor(top, bottom, slot.minY, slot.maxY)
        image = CGRect(x: x + (image.minX - x) * scale, y: y + (image.minY - y) * scale,
                       width: image.width * scale, height: image.height * scale)
        return folded(grown)
    }
}

/// Draws one `Page` into any `CGContext` using the SAME `SlotGeometry`
/// functions as the screen renderer (shared invariant 3): one global flip to
/// top-left-origin coordinates, then every rect is exactly what `PageView`
/// computes. Works against bitmap contexts too — the pixel-probe tests use
/// that to verify orientation without parsing PDF content streams.
struct PDFPageRenderer {

    let style: BookStyle
    let refsByID: [PhotoID: PhotoRef]
    let maxDPI: Double
    let pageNumbers: [UUID: TextSlot]
    let book: Book

    init(book: Book, maxDPI: Double) {
        self.book = book
        self.style = book.style
        self.refsByID = Dictionary(book.photoLibrary.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
        self.maxDPI = maxDPI
        self.pageNumbers = Dictionary(book.pages.compactMap { page in
            book.printedPageNumber(on: page).map { (page.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Fills the WHOLE media box with the page background (bleed strips carry
    /// background — D1), then maps the page's normalized space onto
    /// `contentRect` (top-left-origin points; the trim rect for bleed
    /// targets). Photos stream one at a time: fetch → downsample → draw →
    /// release (the local `image` goes out of scope every iteration).
    /// `backgroundFillRect` bounds the background fill. `nil` (default) fills
    /// the whole media box — the original behavior, so every existing caller is
    /// byte-identical. The cover sheet passes the back panel here so drawing the
    /// back cover does not repaint (and erase) the already-drawn front panel.
    /// `bleed` = the edges photos run past, to be cut off, and how far.
    func draw(page: Page, in context: CGContext, mediaSize: CGSize,
              contentRect: CGRect, imageStore: any ImageStore,
              backgroundFillRect: CGRect? = nil, bleed: PageBleed = PageBleed()) async throws {
        let bg = ColorHex.components(book.backgroundHex(of: page))
        context.setFillColor(CGColor(srgbRed: bg.red, green: bg.green, blue: bg.blue, alpha: 1))
        context.fill(backgroundFillRect ?? CGRect(origin: .zero, size: mediaSize))

        context.saveGState()
        // The one global flip (D4): after this, top-left-origin coordinates —
        // SlotGeometry's convention — land exactly where PageView puts them.
        context.translateBy(x: 0, y: mediaSize.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: contentRect.minX, y: contentRect.minY)
        defer { context.restoreGState() }

        let renderSize = contentRect.size
        let radius = SlotGeometry.cornerRadius(style: style, in: renderSize)

        for slot in page.photoSlots {
            let slotRect = SlotGeometry.rect(for: slot.frame, in: renderSize)
            if slot.photoID == nil, book.hidesEmptySlots(of: page) { continue }
            guard let photoID = slot.photoID else {
                // Empty slot: the screen shows a light gray well; WYSIWYG.
                fill(slotRect, white: 0.85, radius: radius, in: context)
                continue
            }
            // Preflight blocks missing photos before any rendering (D8);
            // reaching here with one is a programmer error upstream, but
            // never draw garbage into a print file — draw the gray well.
            guard let ref = refsByID[photoID], !ref.isMissing else {
                fill(slotRect, white: 0.8, radius: radius, in: context)
                continue
            }
            let full = try await imageStore.fullImage(for: photoID)
            var drawRect = SlotGeometry.imageDrawRect(
                slotRect: slotRect, crop: slot.crop,
                pixelWidth: full.width, pixelHeight: full.height)
            let clip = radius > 0 ? slotRect : bleed.extend(slotRect, frame: slot.frame, image: &drawRect)
            let budget = PDFDownsampler.maxPixelSize(drawnPointSize: drawRect.size,
                                                     maxDPI: maxDPI)
            let image = PDFDownsampler.compressed(PDFDownsampler.downsample(full, maxPixelSize: budget),
                                                  quality: maxDPI > PDFExporter.digitalDPI ? 0.92 : 0.8)

            context.saveGState()
            context.addPath(CGPath(roundedRect: clip, cornerWidth: radius,
                                   cornerHeight: radius, transform: nil))
            context.clip()
            // Local counter-flip around drawRect (D4): CGContext.draw renders
            // bottom-up; y → (minY + maxY) − y maps drawRect onto itself with
            // the image upright.
            context.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(image, in: drawRect)
            context.restoreGState()
        }

        for slot in page.textSlots + [pageNumbers[page.id]].compactMap({ $0 }) {
            let slotRect = SlotGeometry.rect(for: slot.frame, in: renderSize)
            PDFText.draw(slot, style: style, slotRect: slotRect, renderHeight: renderSize.height, in: context)
        }
    }

    private func fill(_ rect: CGRect, white: CGFloat, radius: Double, in context: CGContext) {
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius,
                               cornerHeight: radius, transform: nil))
        context.clip()
        context.setFillColor(CGColor(srgbRed: white, green: white, blue: white, alpha: 1))
        context.fill(rect)
        context.restoreGState()
    }
}
