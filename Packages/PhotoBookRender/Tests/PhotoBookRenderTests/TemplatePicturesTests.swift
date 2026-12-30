import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PhotoBookCore
@testable import PhotoBookRender

/// Draws the starter templates with the PDF code; writes nothing in a normal test run:
/// TEMPLATE_PICTURES=<out folder> TEMPLATE_PHOTOS=<jpg folder> swift test --filter TemplatePicturesTests
/// `Designs/<id>.jpg` goes to SetupFeature, `sheets/<id>.jpg` shows the whole start of the book.
@MainActor @Suite struct TemplatePicturesTests {

    private nonisolated static let environment = ProcessInfo.processInfo.environment

    private struct FileStore: ImageStore {
        let files: [PhotoID: URL]
        func thumbnail(for id: PhotoID, maxPixelSize: Int) async throws -> CGImage {
            try #require(files[id].flatMap { TemplatePicturesTests.load($0, maxPixelSize: maxPixelSize) })
        }
        func fullImage(for id: PhotoID) async throws -> CGImage { try await thumbnail(for: id, maxPixelSize: 2000) }
    }

    private nonisolated static func load(_ url: URL, maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize] as CFDictionary)
        }
    }

    @Test(.enabled(if: environment["TEMPLATE_PICTURES"] != nil))
    func drawTemplates() async throws {
        let out = URL(fileURLWithPath: Self.environment["TEMPLATE_PICTURES"]!)
        let folder = URL(fileURLWithPath: try #require(Self.environment["TEMPLATE_PHOTOS"]))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let fonts = DownloadedFonts.shared
        try await fonts.download(fonts.missing(StarterTemplate.all.flatMap(\.fonts)))
        #expect(fonts.missing(StarterTemplate.all.flatMap(\.fonts)).isEmpty)

        let sizes = try files.map { file in
            let image = try #require(Self.load(file, maxPixelSize: 400))
            return (image.width * 10, image.height * 10)
        }
        let store = FileStore(files: Dictionary(uniqueKeysWithValues: files.map { (PhotoID(rawValue: $0.lastPathComponent), $0) }))
        let preset = try #require(PresetLibrary.preset(id: "blurb-standard-portrait"))
        // With their own turn these would show a title on a face or on a bright spot.
        let starts = ["showground": 3, "salon": 30, "runway": 15, "slide-evening": 4, "edge-to-edge": 20, "naturalist": 35, "wall-to-wall": 25]
        for (index, template) in StarterTemplate.all.enumerated() {
            let start = starts[template.id] ?? index
            let refs = files.indices.map { n in
                let k = (n + start * 7) % files.count
                return PhotoRef(id: PhotoID(rawValue: files[k].lastPathComponent), source: .file(bookmark: Data()),
                                pixelWidth: sizes[k].0, pixelHeight: sizes[k].1,
                                captureDate: Date(timeIntervalSince1970: Double(n) * 3600))
            }
            let book = BookEngine().makeBook(title: "Slow Roads", photos: refs, preset: preset, template: template,
                                             seed: 7, contentsTitle: "Contents")
            // The cover alone, then facing pages.
            let rows = [[book.pages[0]]] + stride(from: 1, to: min(book.pages.count, 23), by: 2).map {
                Array(book.pages[$0..<min($0 + 2, book.pages.count)])
            }
            // A chapter's first pages, or the first ones after them with a photo and text.
            let first = book.pages.firstIndex { $0.chapterTitle != nil } ?? 1
            let chapter = rows.dropFirst((first + 1) / 2).filter { $0.contains { !$0.photoSlots.isEmpty } && $0.contains { !$0.textSlots.isEmpty } }
            let opening = try #require(chapter.first)
            try await write([opening], of: book, trim: preset.trimSize, pageHeight: 264, gap: 0, store: store,
                            to: out.appending(path: "Designs/\(template.id).jpg"))
            try await write(rows, of: book, trim: preset.trimSize, pageHeight: 420, gap: 14, store: store,
                            to: out.appending(path: "sheets/\(template.id).jpg"))
        }
    }

    /// Up to four facing pairs a row.
    private nonisolated func write(_ pairs: [[Page]], of book: Book, trim: SizeInches, pageHeight: Int, gap: Int,
                       store: FileStore, to url: URL) async throws {
        let columns = min(pairs.count, 4), lines = (pairs.count + columns - 1) / columns
        let media = CGSize(width: trim.width * 72, height: trim.height * 72)
        let scale = CGFloat(pageHeight) / media.height, pageWidth = Int(media.width * scale)
        let size = (width: columns * (2 * pageWidth + gap) + gap, height: lines * (pageHeight + gap) + gap)
        let context = try #require(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let renderer = PDFPageRenderer(book: book, maxDPI: 100)
        for (n, pair) in pairs.enumerated() {
            for (side, page) in pair.enumerated() {
                context.saveGState()
                context.translateBy(x: CGFloat(gap + (n % columns) * (2 * pageWidth + gap) + (page.role == .cover && pairs.count > 1 ? 1 : side) * pageWidth),
                                    y: CGFloat(size.height - (n / columns + 1) * (pageHeight + gap)))
                context.scaleBy(x: scale, y: scale)
                context.clip(to: CGRect(origin: .zero, size: media))
                try await renderer.draw(page: page, in: context, mediaSize: media,
                                        contentRect: CGRect(origin: .zero, size: media), imageStore: store)
                context.restoreGState()
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()),
                                   [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }
}
