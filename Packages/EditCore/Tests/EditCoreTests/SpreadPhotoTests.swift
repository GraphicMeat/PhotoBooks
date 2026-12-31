import Foundation
import PhotoBookCore
import Testing
@testable import EditCore

/// A photo across the fold is stored as one slot on each page. To the user it
/// is one photo, so every edit reaches both halves.
@Suite struct SpreadPhotoTests {

    private typealias Fixture = EditMutationsTests
    private static let p2 = PhotoID(rawValue: "p2"), p3 = PhotoID(rawValue: "p3"), p5 = PhotoID(rawValue: "p5")

    /// Pages 1 and 2 share p2 across the fold; p3 is on the left page alone.
    private static func book() -> Book {
        let spread = Spread(id: Fixture.uuid("E0"), origin: .template(id: "test"), photoSlots: [
            SpreadPhotoSlot(frame: NormRect(x: 0.2, y: 0, width: 0.8, height: 0.5), photoID: p2),
            SpreadPhotoSlot(frame: NormRect(x: 0, y: 0.5, width: 0.4, height: 0.5), photoID: p3)
        ])
        let halves = spread.slice()
        var book = Fixture.fixtureBook()
        book.spreads = [spread]
        for (index, slots, half) in [(1, halves.left, SpreadHalf.left), (2, halves.right, .right)] {
            book.pages[index].photoSlots = slots.photoSlots
            book.pages[index].spreadID = spread.id
            book.pages[index].half = half
        }
        return book
    }

    private static func left(_ book: Book) -> PhotoSlot { book.pages[1].photoSlots[0] }
    private static func right(_ book: Book) -> PhotoSlot { book.pages[2].photoSlots[0] }

    /// The halves show one uncut photo: the right starts where the left ends.
    private static func meet(_ book: Book) -> Bool {
        let l = left(book), r = right(book)
        return l.photoID == r.photoID && abs(l.crop.maxX - r.crop.x) < 1e-9
            && l.crop.y == r.crop.y && l.crop.height == r.crop.height
            && abs(l.crop.width / l.frame.width - r.crop.width / r.frame.width) < 1e-9
    }

    @Test func aSlotKnowsTheOtherHalfOfItsPhoto() {
        let book = Self.book()
        let halves = [Self.left(book).id, Self.right(book).id]
        #expect(book.photoSlotIDs(with: halves[0]) == halves)
        #expect(book.photoSlotIDs(with: halves[1]) == halves)
        let single = book.pages[1].photoSlots[1].id
        #expect(book.photoSlotIDs(with: single) == [single])
        #expect(book.photoSlotIDs(with: Fixture.coverSlotID) == [Fixture.coverSlotID])
    }

    @Test(arguments: [1, 2]) func replacingEitherHalfReplacesTheWholePhoto(page: Int) {
        var book = Self.book()
        EditMutations.assignPhoto(in: &book, photoID: Self.p5, toSlot: book.pages[page].photoSlots[0].id,
                                  pageSize: Fixture.pageSize)
        #expect(Self.left(book).photoID == Self.p5)
        #expect(Self.meet(book))
        #expect(Self.left(book).isLocked && Self.right(book).isLocked)
        #expect(book.spreads[0].photoSlots.map(\.photoID) == [Self.p5, Self.p3])
        #expect(book.pages[1].photoSlots[1].photoID == Self.p3)
        // Cut to the shape of the whole frame, 1.6 pages wide and half a page high.
        let aspect = book.photoLibrary.first { $0.id == Self.p5 }!.aspectRatio
        let crop = book.spreads[0].photoSlots[0].crop
        #expect(abs(crop.aspectRatio * aspect - 3.2) < 1e-9)
    }

    @Test func replacingMendsAPhotoWhoseHalvesAlreadyDiffer() {
        var book = Self.book()
        book.pages[2].photoSlots[0].photoID = Self.p3
        book.pages[2].photoSlots[0].frame.y = 0.3
        EditMutations.assignPhoto(in: &book, photoID: Self.p5, toSlot: Self.left(book).id, pageSize: Fixture.pageSize)
        #expect(Self.meet(book))
        #expect(Self.right(book).frame.y == 0)
    }

    @Test func replacingAPhotoOnOnePageOfASpreadLastsThroughALayoutChange() {
        var book = Self.book()
        EditMutations.assignPhoto(in: &book, photoID: Self.p5, toSlot: book.pages[1].photoSlots[1].id,
                                  pageSize: Fixture.pageSize)
        #expect(book.spreads[0].photoSlots.map(\.photoID) == [Self.p2, Self.p5])
        #expect(Self.left(book).photoID == Self.p2)
    }

    @Test func swappingMovesTheWholePhoto() {
        var book = Self.book()
        let single = book.pages[1].photoSlots[1].id
        EditMutations.swapPhotos(in: &book, slotA: Self.right(book).id, slotB: single, pageSize: Fixture.pageSize)
        #expect(Self.left(book).photoID == Self.p3)
        #expect(Self.meet(book))
        #expect(book.pages[1].photoSlots[1].photoID == Self.p2)
    }

    @Test func swappingAPhotoWithItsOwnOtherHalfChangesNothing() {
        var book = Self.book()
        let before = book
        EditMutations.swapPhotos(in: &book, slotA: Self.left(book).id, slotB: Self.right(book).id,
                                 pageSize: Fixture.pageSize)
        #expect(book == before)
    }

    @Test func croppingMovesBothHalves() {
        var book = Self.book()
        let crop = NormRect(x: 0.1, y: 0.2, width: 0.8, height: 0.25)
        EditMutations.setCrop(in: &book, slotID: Self.right(book).id, crop: crop)
        #expect(Self.meet(book))
        #expect(Self.left(book).crop.x == 0.1)
        #expect(abs(Self.right(book).crop.maxX - 0.9) < 1e-9)
        #expect(book.spreads[0].photoSlots[0].crop == crop)
    }

    @Test func lockingReachesBothHalves() {
        var book = Self.book()
        EditMutations.togglePhotoSlotLock(in: &book, slotID: Self.right(book).id)
        #expect(Self.left(book).isLocked && Self.right(book).isLocked)
        EditMutations.setPhotoSlotLock(in: &book, slotID: Self.left(book).id, isLocked: false)
        #expect(!Self.left(book).isLocked && !Self.right(book).isLocked)
    }

    @Test func oneHalfCannotBeDraggedOffTheOther() {
        var book = Self.book()
        let before = book
        EditMutations.setFrame(in: &book, slotID: Self.right(book).id, frame: NormRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
        #expect(book == before)
    }

    @Test func removingAPhotoFromTheBookEmptiesTheSpreadToo() {
        var book = Self.book()
        EditMutations.removePhotoFromBook(in: &book, photoID: Self.p2)
        #expect(book.spreads[0].photoSlots.map(\.photoID) == [nil, Self.p3])
    }
}
