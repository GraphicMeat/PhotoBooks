import Foundation
import Testing
@testable import PhotoBookCore

/// Issue #6: breakfast photos turned up pages later, among the day's sights.
/// A holiday day without a 3 h pause is ONE event, and shots alternate between
/// portrait and landscape: page filling must not move photos across pages.
@Suite struct ChronologicalPagesTests {

    private let preset = PresetLibrary.all()[0]

    /// 60 shots, 12 min apart: a portrait breakfast (0..<10), landscape
    /// sights, and portrait shots again in the afternoon and evening.
    private func holidayDay() -> [PhotoRef] {
        (0..<60).map { i in
            let portrait = i < 10 || (35..<40).contains(i) || i >= 55
            return PhotoRef(id: PhotoID(rawValue: "p\(i)"), source: .file(bookmark: Data()),
                            pixelWidth: portrait ? 3000 : 4000, pixelHeight: portrait ? 4000 : 3000,
                            captureDate: Date(timeIntervalSinceReferenceDate: Double(i) * 720))
        }
    }

    private func pages(_ book: Book) -> [[Int]] {
        book.pages.filter { $0.role == .standard }
            .map { $0.photoSlots.compactMap { $0.photoID.flatMap { Int($0.rawValue.dropFirst()) } } }
    }

    @Test(arguments: [PhotoOrder.oldestFirst, .newestFirst])
    func mixedOrientationDayStaysInOrder(order: PhotoOrder) {
        var style = BookStyle.standard
        style.photoOrder = order
        let book = BookEngine().makeBook(title: "T", photos: holidayDay(), preset: preset,
                                         style: style, seed: 1)
        #expect(pages(book).flatMap { $0 } == (order == .oldestFirst ? Array(0..<60) : Array((0..<60).reversed())))
    }

    /// A book already scrambled by an older version is put right by switching
    /// the order there and back.
    @Test func resequenceKeepsMixedOrientationsInOrder() {
        let engine = BookEngine()
        var book = engine.makeBook(title: "T", photos: holidayDay(), preset: preset,
                                   style: .standard, seed: 1)
        // Scramble it like the old packer did: photos swapped across pages.
        let interior = book.pages.indices.filter { book.pages[$0].role == .standard }
        for (a, b) in zip(interior, interior.dropFirst(4)) {
            let moved = book.pages[a].photoSlots[1].photoID
            book.pages[a].photoSlots[1].photoID = book.pages[b].photoSlots[1].photoID
            book.pages[b].photoSlots[1].photoID = moved
        }
        #expect(pages(book).flatMap { $0 } != Array(0..<60))
        let newest = engine.resequence(book, order: .newestFirst, preset: preset, seed: 2)
        #expect(pages(newest).flatMap { $0 } == Array((0..<60).reversed()))
        let back = engine.resequence(newest, order: .oldestFirst, preset: preset, seed: 3)
        #expect(pages(back).flatMap { $0 } == Array(0..<60))
    }
}
