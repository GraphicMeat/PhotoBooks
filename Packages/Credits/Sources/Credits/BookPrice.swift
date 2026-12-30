import Foundation
import PhotoBookCore

/// What a book costs, in credits. The one place to change these prices.
public enum BookPrice: Equatable, Sendable {
    /// A standard size with little text. The only kind Lifetime covers.
    case photoBook
    /// A standard size with more than `wordLimit` words.
    case textBook
    /// A size the user typed, with any amount of text.
    case customSize

    public static let wordLimit = 2000

    public var credits: Int {
        switch self {
        case .photoBook: 1
        case .textBook: 2
        case .customSize: 4
        }
    }

    /// The highest credit number a receipt can have: number 1 pays for a
    /// photo book, 2 and up for the other kinds.
    static let lastCreditNumber = 5
}

extension Book {
    public var price: BookPrice {
        if isCustomSize { return .customSize }
        return wordCount > BookPrice.wordLimit ? .textBook : .photoBook
    }

    /// Words on all pages, without the contents page the app writes itself
    /// and a template's sample text.
    /// Counted by the language's own rules: Japanese and Chinese have no spaces.
    /// Text on a two-page spread is on its pages too, so spreads are not read.
    var wordCount: Int {
        (pages + [backCover].compactMap { $0 }).flatMap(\.textSlots).filter { $0.isContents != true && !$0.isPlaceholder }
            .reduce(0) { sum, slot in
                let text = slot.text.string
                var words = 0
                text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in
                    words += 1
                }
                return sum + words
            }
    }
}
