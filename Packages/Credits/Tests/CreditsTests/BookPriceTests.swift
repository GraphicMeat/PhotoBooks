import Foundation
import PhotoBookCore
import Testing
@testable import Credits

@Suite struct BookPriceTests {
    private func book(words: Int, preset: String = "blurb-small-square") -> Book {
        var book = Book(title: "T", presetID: preset, style: .standard)
        // Spread over two pages, as long text is.
        book.pages = [words / 2, words - words / 2].map { count in
            var page = Page(role: .standard, origin: .template(id: "hero-inset"))
            page.textSlots = [slot(Array(repeating: "word", count: count).joined(separator: " "))]
            return page
        }
        return book
    }

    private func slot(_ text: String, isContents: Bool? = nil) -> TextSlot {
        TextSlot(frame: .full, text: StyledText(string: text, fontName: "Baskerville", pointSizeFactor: 0.02,
                                                colorHex: "#000000", alignment: .leading), isContents: isContents)
    }

    @Test func theThreePrices() {
        #expect([BookPrice.photoBook, .textBook, .customSize].map(\.credits) == [1, 2, 4])
    }

    @Test func moreThanTwoThousandWordsIsATextBook() {
        #expect(book(words: 0).price == .photoBook)
        #expect(book(words: 2000).price == .photoBook)
        #expect(book(words: 2001).price == .textBook)
    }

    @Test func aCustomSizeCostsTheSameWithAndWithoutText() {
        #expect(book(words: 0, preset: "custom-9.1x10.2").price == .customSize)
        #expect(book(words: 5000, preset: "custom-9.1x10.2").price == .customSize)
    }

    @Test func theContentsPageIsNotCounted() {
        var book = book(words: 2000)
        book.pages[0].textSlots.append(slot("Contents Waltzer 12", isContents: true))
        #expect(book.price == .photoBook)
    }

    @Test func aTemplatesSampleTextCountsOnceItIsChanged() {
        var book = book(words: 2000)
        var sample = slot("Lorem ipsum dolor")
        sample.placeholder = sample.text.string
        book.pages[0].textSlots.append(sample)
        #expect(book.price == .photoBook)
        book.pages[0].textSlots[1].text.string = "Our summer"
        #expect(book.price == .textBook)
    }

    @Test func wordsAreCountedWithoutSpacesInJapanese() {
        var book = book(words: 0)
        book.pages[0].textSlots = [slot(String(repeating: "私は写真が好きです。", count: 1000))]
        #expect(book.price == .textBook)
    }

    @Test func everyCreditHasItsOwnDigest() {
        let photos = [PhotoFingerprint(id: "a", capturedAt: 1, width: 2, height: 3)]
        let digests = (1...BookPrice.lastCreditNumber).map { BookUnlockRule.digest(of: photos, credit: $0) }
        #expect(Set(digests).count == digests.count)
        #expect(digests[0] == BookUnlockRule.digest(of: photos), "paid books keep their receipts")
    }
}
