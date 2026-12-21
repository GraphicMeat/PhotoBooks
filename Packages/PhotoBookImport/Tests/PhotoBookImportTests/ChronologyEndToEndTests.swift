import Foundation
import PhotoBookCore
import Testing
import UniformTypeIdentifiers
@testable import PhotoBookImport

/// Issue #6: a holiday folder whose filenames are not in capture order came
/// out in filename order. Folder import → book, end to end.
@Suite struct ChronologyEndToEndTests {

    /// 24 shots, 20 min apart (one event), written with filenames in a
    /// scrambled order. `true` capture time lives in `dateField`; TIFF
    /// DateTime (export time) follows filename order, like an editor export.
    private func writeHoliday(_ folder: URL, portraitEvery: Int?,
                              dateField: (String) -> (exifOriginal: String?, exifDigitized: String?, xmp: [String: String]))
    throws -> [PhotoID: Date] {
        let base = Date(timeIntervalSince1970: 1_720_000_000) // 2024-07-03 09:46 UTC
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let n = 24
        // Filename rank for shot i: a fixed scramble (7 is coprime with 24).
        var truth: [PhotoID: Date] = [:]
        for i in 0..<n {
            let shot = base.addingTimeInterval(Double(i) * 20 * 60)
            let name = String(format: "IMG_%04d.jpg", (i * 7) % n)
            let export = fmt.string(from: Date(timeIntervalSince1970: 1_734_000_000 + Double((i * 7) % n)))
            let fields = dateField(fmt.string(from: shot))
            let portrait = portraitEvery.map { i % $0 == 0 } ?? false
            let url = folder.appendingPathComponent(name)
            try FixtureFactory.writeImage(
                at: url,
                pixelWidth: portrait ? 40 : 60, pixelHeight: portrait ? 60 : 40,
                type: .jpeg,
                exifDateTimeOriginal: fields.exifOriginal,
                tiffDateTime: export,
                exifDateTimeDigitized: fields.exifDigitized,
                xmpDates: fields.xmp)
            // Key by both spellings of the temp path (/var vs /private/var).
            truth[MetadataReader.photoID(forFileAt: url)] = shot
            truth[MetadataReader.photoID(forFileAt: url.resolvingSymlinksInPath())] = shot
        }
        return truth
    }

    private func importAndBuild(_ folder: URL) async throws -> (refs: [PhotoRef], book: Book) {
        let provider = FileSystemProvider()
        let collection = try provider.makeCollection(fromFolder: folder)
        let refs = try await provider.photoRefs(in: collection)
        let book = BookEngine().makeBook(title: "Holiday", photos: refs,
                                         preset: PresetLibrary.all()[0], style: .standard, seed: 1)
        return (refs, book)
    }

    /// Interior pages as TRUE capture-time sets, in page order.
    private func pageDates(_ book: Book, _ truth: [PhotoID: Date]) -> [[Date]] {
        book.pages.filter { $0.role != .cover }.map { page in
            page.photoSlots.compactMap(\.photoID).compactMap { truth[$0] }
        }.filter { !$0.isEmpty }
    }

    @Test(arguments: ["exifDigitized", "xmpCreateDate", "exifOriginal"], [nil, 5])
    func exportedHolidayFolderReadsInCaptureOrder(field: String, portraitEvery: Int?) async throws {
        let folder = try FixtureFactory.makeTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let truth = try writeHoliday(folder, portraitEvery: portraitEvery) { exif in
            switch field {
            case "exifDigitized": return (nil, exif, [:])
            case "xmpCreateDate":
                let iso = exif.replacingOccurrences(of: ":", with: "-", options: [], range: exif.startIndex..<exif.index(exif.startIndex, offsetBy: 10))
                    .replacingOccurrences(of: " ", with: "T")
                return (nil, nil, ["xmp:CreateDate": iso])
            default: return (exif, nil, [:])
            }
        }
        let (refs, book) = try await importAndBuild(folder)

        // The capture time is what got read, not the export time.
        #expect(refs.count == 24)
        for ref in refs { #expect(ref.captureDate == truth[ref.id]) }

        // Every page's photos come after every photo on the page before.
        let pages = pageDates(book, truth)
        for (a, b) in zip(pages, pages.dropFirst()) {
            #expect(a.max()! <= b.min()!)
        }
        #expect(pages.joined().count == 24)
    }
}
