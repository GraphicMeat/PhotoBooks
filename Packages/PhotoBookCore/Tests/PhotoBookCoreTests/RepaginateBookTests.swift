import Foundation
import Testing
@testable import PhotoBookCore

@MainActor
@Suite struct RepaginateBookTests {

    private let preset = PresetLibrary.all()[0]

    private func photo(_ i: Int, weight: Int? = nil) -> PhotoRef {
        PhotoRef(id: PhotoID(rawValue: "p\(i)"),
                 source: .file(bookmark: Data()),
                 pixelWidth: 4000, pixelHeight: 3000,
                 captureDate: Date(timeIntervalSince1970: TimeInterval(i)),
                 userWeight: weight)
    }

    private func makeBook(_ count: Int) -> (BookEngine, Book) {
        let engine = BookEngine()
        let photos = (0..<count).map { photo($0) }
        let book = engine.makeBook(title: "T", photos: photos, preset: preset,
                                   style: BookStyle.standard, seed: 42)
        return (engine, book)
    }

    private func allPlacedPhotoIDs(_ book: Book) -> [PhotoID] {
        book.pages.flatMap { $0.photoSlots.compactMap(\.photoID) }
    }

    @Test func preservesEveryPhotoWhenNoWeightsChanged() {
        let (engine, book) = makeBook(12)
        let before = Set(allPlacedPhotoIDs(book))
        let after = engine.repaginateBook(book, preset: preset, seed: 7)
        #expect(Set(allPlacedPhotoIDs(after)) == before)
    }

    @Test func raisingAWeightGivesThatPhotoFewerCompanions() {
        let (engine, book0) = makeBook(12)
        var book = book0
        let target = book.pages
            .first(where: { $0.role == .standard && $0.photoSlots.count > 1 })!
            .photoSlots.compactMap(\.photoID).first!
        let idx = book.photoLibrary.firstIndex(where: { $0.id == target })!
        book.photoLibrary[idx].userWeight = ImportanceWeight.maxWeight

        let after = engine.repaginateBook(book, preset: preset, seed: 7)
        let pageWithTarget = after.pages.first { $0.photoSlots.contains { $0.photoID == target } }!
        #expect(pageWithTarget.photoSlots.count == 1)
        #expect(Set(allPlacedPhotoIDs(after)) == Set(allPlacedPhotoIDs(book)))
    }

    @Test func lockedPageIsUntouched() {
        let (engine, book0) = makeBook(12)
        var book = book0
        let lockedIdx = book.pages.firstIndex { $0.role == .standard }! + 1
        book.pages[lockedIdx].isLocked = true
        let lockedSnapshot = book.pages[lockedIdx]

        let after = engine.repaginateBook(book, preset: preset, seed: 7)
        let stillThere = after.pages.first { $0.id == lockedSnapshot.id }
        #expect(stillThere == lockedSnapshot)
    }

    /// An empty page someone put in stays where it is when photos are shared out again.
    @Test func emptyPageKeepsItsPlace() {
        let (engine, book0) = makeBook(12)
        var book = book0
        let blank = Page(origin: .template(id: "blank"))
        book.pages.insert(blank, at: 3)
        let first = book.pages[1].id
        for after in [engine.repaginateBook(book, preset: preset, seed: 7),
                      engine.repaginate(book, fromPageID: first, delta: 1, preset: preset, seed: 7),
                      engine.repaginate(book, fromPageID: first, delta: -1, preset: preset, seed: 7),
                      engine.resequence(book, order: .newestFirst, preset: preset, seed: 7)] {
            #expect(after.pages.contains(blank))
            #expect(Set(allPlacedPhotoIDs(after)) == Set(allPlacedPhotoIDs(book)))
        }
        // The layout strip counts the same photos.
        #expect(engine.layoutOptions(for: first, in: book, preset: preset).map(\.count).max() ?? 0
            <= book.pages[1...2].flatMap(\.photoSlots).count)
    }

    @Test func coverPageIsUntouched() {
        let (engine, book) = makeBook(8)
        let cover = book.pages.first { $0.role == .cover }!
        let after = engine.repaginateBook(book, preset: preset, seed: 7)
        #expect(after.pages.first { $0.role == .cover } == cover)
    }

    @Test func isDeterministicForSameSeed() {
        let (engine, book) = makeBook(12)
        #expect(engine.repaginateBook(book, preset: preset, seed: 7)
             == engine.repaginateBook(book, preset: preset, seed: 7))
    }

    @Test func edgeStyleAndBackgroundOverridesSurvive() {
        let (engine, book0) = makeBook(12)
        var book = book0
        let idx = book.pages.firstIndex { $0.role == .standard && $0.spreadID == nil && !$0.isLocked }!
        book.pages[idx].edgeStyleOverride = .borderless
        book.pages[idx].backgroundColorHex = "#123456"
        let pageID = book.pages[idx].id
        let after = engine.repaginateBook(book, preset: preset, seed: 7)
        let same = after.pages.first { $0.id == pageID }!
        #expect(same.edgeStyleOverride == .borderless)
        #expect(same.backgroundColorHex == "#123456")
    }

    @Test func spreadMemberIsUntouched() throws {
        let (engine, book0) = makeBook(14)
        // Convert the first two interior standard pages into a spread.
        let leftID = book0.pages.first { $0.role == .standard && $0.spreadID == nil }!.id
        let withSpread = engine.convertToSpread(book0, leftPageID: leftID, preset: preset, seed: 1)
        // Only proceed if a spread was actually formed.
        let member = withSpread.pages.first { $0.spreadID != nil }
        try #require(member != nil)
        let snapshot = member!
        let after = engine.repaginateBook(withSpread, preset: preset, seed: 7)
        #expect(after.pages.first { $0.id == snapshot.id } == snapshot)
    }

    // MARK: Holding a raised photo on its page

    private func raise(_ photo: PhotoID, to weight: Int, in book: Book) -> Book {
        var book = book
        book.photoLibrary[book.photoLibrary.firstIndex { $0.id == photo }!].userWeight = weight
        return book
    }

    private func companionedPage(_ book: Book) -> Page {
        book.pages.first { $0.role == .standard && $0.photoSlots.count >= 3 }!
    }

    @Test func holdingShrinksThePageToThePhotosCapacityAndKeepsItThere() {
        let (engine, book0) = makeBook(18)
        let page = companionedPage(book0)
        let photo = page.photoSlots[1].photoID!
        let weight = ImportanceWeight.weight(shrinkingPageOf: page.photoSlots.count, atLeast: 3)
        let book = raise(photo, to: weight, in: book0)

        let after = engine.repaginate(book, fromPageID: page.id, holding: photo, preset: preset, seed: 7)

        let held = after.pages.first { $0.id == page.id }!
        #expect(held.photoSlots.count == ImportanceWeight.pageCapacity(forUserWeight: weight))
        #expect(held.photoSlots.count < page.photoSlots.count)
        #expect(held.photoSlots.contains { $0.photoID == photo })
        #expect(Set(allPlacedPhotoIDs(after)) == Set(allPlacedPhotoIDs(book)))
    }

    @Test func holdingAPhotoPastTheCapacityPullsItBackOntoThePage() {
        let (engine, book0) = makeBook(18)
        let page = companionedPage(book0)
        let last = page.photoSlots.last!.photoID!
        let book = raise(last, to: ImportanceWeight.maxWeight, in: book0)

        let after = engine.repaginate(book, fromPageID: page.id, holding: last, preset: preset, seed: 7)

        #expect(after.pages.first { $0.id == page.id }!.photoSlots.map(\.photoID) == [last])
    }

    @Test func holdingLeavesEarlierPagesUntouched() {
        let (engine, book0) = makeBook(30)
        let index = book0.pages.lastIndex { $0.role == .standard && $0.photoSlots.count >= 3 }!
        let photo = book0.pages[index].photoSlots[1].photoID!
        let book = raise(photo, to: ImportanceWeight.maxWeight, in: book0)

        let after = engine.repaginate(book, fromPageID: book.pages[index].id, holding: photo,
                                      preset: preset, seed: 7)

        #expect(Array(after.pages[..<index]) == Array(book.pages[..<index]))
    }

    @Test func holdingIsANoOpOnALockedPage() {
        let (engine, book0) = makeBook(18)
        var book = book0
        let index = book.pages.firstIndex { $0.role == .standard && $0.photoSlots.count >= 3 }!
        book.pages[index].isLocked = true
        let photo = book.pages[index].photoSlots[1].photoID!
        book = raise(photo, to: ImportanceWeight.maxWeight, in: book)

        #expect(engine.repaginate(book, fromPageID: book.pages[index].id, holding: photo,
                                  preset: preset, seed: 7) == book)
    }

    @Test func aRaisedPhotoCapsItsPageInAWholeBookReflow() {
        let (engine, book0) = makeBook(18)
        let page = companionedPage(book0)
        let photo = page.photoSlots[1].photoID!
        let book = raise(photo, to: ImportanceWeight.maxWeight - 1, in: book0)

        let after = engine.repaginateBook(book, preset: preset, seed: 7)

        let landed = after.pages.first { $0.role == .standard && $0.photoSlots.contains { $0.photoID == photo } }!
        #expect(landed.photoSlots.count <= 2)
        #expect(Set(allPlacedPhotoIDs(after)) == Set(allPlacedPhotoIDs(book)))
    }

    /// Pinning weight 1 (Smaller at its floor) must not change any grouping.
    @Test func userWeightOfOneDoesNotChangePacking() {
        let (engine, book) = makeBook(18)
        var pinned = book
        for i in pinned.photoLibrary.indices { pinned.photoLibrary[i].userWeight = 1 }

        let groups = { (b: Book) in b.pages.map { $0.photoSlots.map(\.photoID) } }
        #expect(groups(engine.repaginateBook(pinned, preset: preset, seed: 7))
             == groups(engine.repaginateBook(book, preset: preset, seed: 7)))
    }
}
