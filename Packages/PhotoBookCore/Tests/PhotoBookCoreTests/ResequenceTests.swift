import Foundation
import Testing
@testable import PhotoBookCore

@MainActor
@Suite struct ResequenceTests {

    private let preset = PresetLibrary.all()[0]

    /// Id "p<N>" is taken N hours after the reference date: higher N = newer.
    private func photo(_ n: Int) -> PhotoRef {
        PhotoRef(id: PhotoID(rawValue: "p\(n)"), source: .file(bookmark: Data()),
                 // One orientation: the packer regroups mixed orientations
                 // inside an event by fit, which would blur the order check.
                 pixelWidth: 4000, pixelHeight: 3000,
                 captureDate: Date(timeIntervalSinceReferenceDate: Double(n) * 3600))
    }

    private func n(_ id: PhotoID) -> Int { Int(id.rawValue.dropFirst())! }

    /// 20 non-panorama photos → cover + several interior pages. Page 2 of the
    /// interior is locked, splitting the reflowable pages into two runs.
    private func makeLockedBook() -> (BookEngine, Book, lockedID: UUID) {
        let engine = BookEngine()
        var book = engine.makeBook(title: "T", photos: (0..<20).map(photo), preset: preset,
                                   style: .standard, seed: 42)
        let standardIdx = book.pages.indices.filter { book.pages[$0].role == .standard }
        let lockedIdx = standardIdx[standardIdx.count / 2]
        book.pages[lockedIdx].isLocked = true
        return (engine, book, book.pages[lockedIdx].id)
    }

    /// Photo-id runs between pinned pages (cover, locked), in page order. Each
    /// page's ids are sorted in `order`'s direction: slot order inside a page
    /// follows layout geometry, not capture date.
    private func runs(_ book: Book, _ order: PhotoOrder = .oldestFirst) -> [[Int]] {
        var result: [[Int]] = [[]]
        for page in book.pages {
            if page.role == .standard, !page.isLocked, page.spreadID == nil {
                let ids = page.photoSlots.compactMap(\.photoID).map(n)
                result[result.count - 1].append(contentsOf: order == .oldestFirst ? ids.sorted() : ids.sorted(by: >))
            } else if !result[result.count - 1].isEmpty {
                result.append([])
            }
        }
        return result.filter { !$0.isEmpty }
    }

    private func placed(_ book: Book) -> [PhotoID] {
        book.pages.flatMap { $0.photoSlots.compactMap(\.photoID) }
    }

    @Test func resequenceNewestFirstReordersRunsAroundLockedPage() throws {
        let (engine, book, lockedID) = makeLockedBook()
        #expect(book.pages.filter { $0.role == .standard }.count >= 3)
        let cover = try #require(book.pages.first)
        let locked = try #require(book.pages.first { $0.id == lockedID })
        let lockedIndex = try #require(book.pages.firstIndex { $0.id == lockedID })
        let before = runs(book)
        #expect(before.count == 2)
        #expect(before.allSatisfy { $0 == $0.sorted() })

        let after = engine.resequence(book, order: .newestFirst, preset: preset, seed: 7)

        #expect(after.style.photoOrder == .newestFirst)
        #expect(after.pages.first == cover)
        #expect(after.pages[lockedIndex] == locked)
        let afterRuns = runs(after, .newestFirst)
        #expect(afterRuns.count == 2)
        // Sorted across runs, not just within each: the newest photos fill
        // the first run even though they started in the last one.
        #expect(afterRuns.flatMap { $0 } == afterRuns.flatMap { $0 }.sorted(by: >))
        // Each run keeps its own photo count.
        #expect(afterRuns.map(\.count) == before.map(\.count))
        // No photo lost or duplicated.
        #expect(placed(after).sorted { $0.rawValue < $1.rawValue }
             == placed(book).sorted { $0.rawValue < $1.rawValue })
    }

    @Test func resequenceBackToOldestFirstRestoresAscending() {
        let (engine, book, _) = makeLockedBook()
        let newest = engine.resequence(book, order: .newestFirst, preset: preset, seed: 7)
        let back = engine.resequence(newest, order: .oldestFirst, preset: preset, seed: 7)
        #expect(back.style.photoOrder == .oldestFirst)
        #expect(runs(back).flatMap { $0 } == runs(back).flatMap { $0 }.sorted())
        #expect(Set(placed(back)) == Set(placed(book)))
    }
}
