import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct TextFormatTests {
    private let text = StyledText(string: "One two three\nFour five", fontName: "Baskerville", pointSizeFactor: 0.02)

    @Test func aWordGetsItsOwnLookAndTheRestStays() {
        var text = text
        text.set(\.isItalic, true, in: 4..<7)
        text.set(\.colorHex, "#FF0000", in: 6..<9)
        #expect(text.runs.map(\.range) == [0..<4, 4..<6, 6..<7, 7..<9, 9..<23])
        #expect(text.format(at: 5).isItalic == true && text.format(at: 5).colorHex == "#000000")
        #expect(text.format(at: 6).isItalic == true && text.format(at: 6).colorHex == "#FF0000")
        #expect(text.format(at: 8).isItalic == nil)
        // Back to how the box looks: nothing left to store.
        text.set(\.isItalic, nil, in: 0..<23)
        text.set(\.colorHex, "#000000", in: 5..<9)
        #expect(text.spans == nil)
    }

    @Test func aChangeToTheWholeBoxReachesEveryWord() {
        var text = text
        text.set(\.colorHex, "#FF0000", in: 0..<3)
        text.set(\.isBold, true, in: 0..<3)
        text.set(\.colorHex, "#00FF00")
        #expect(text.colorHex == "#00FF00")
        #expect(text.format(at: 0).colorHex == "#00FF00" && text.format(at: 0).isBold == true)
        text.set(\.isUnderlined, true)
        #expect(text.format?.isUnderlined == true)
        text.set(\.isUnderlined, false)
        #expect(text.format == nil)
    }

    @Test func onlyWhatChangedIsSet() {
        var text = text
        let old = text.format(at: 0)
        var new = old
        new.isBold = true
        new.fontName = "Georgia"
        text.change(from: old, to: new, in: 0..<3)
        #expect(text.format(at: 1) == new && text.spans?.count == 1 && text.format(at: 3) == old)
        text.change(from: old, to: new)
        #expect(text.spans == nil && text.fontName == "Georgia" && text.format == TextFormat(isBold: true))
    }

    @Test func paragraphChangesTakeWholeParagraphs() {
        var text = text
        text.set(\.list, .bullet, in: 16..<17)
        #expect(text.format(at: 13).list == nil)
        #expect(text.runs.map(\.range) == [0..<14, 14..<23])
        // The cursor alone is enough.
        text.set(\.alignment, .center, in: 2..<2)
        #expect(text.format(at: 13).alignment == .center && text.format(at: 14).alignment == .leading)
    }

    @Test func looksStayOnTheirWordsWhileTyping() {
        var text = text
        text.set(\.isBold, true, in: 4..<7)
        text.replace(0..<0, with: "Go! ")
        #expect(text.string == "Go! One two three\nFour five")
        #expect(text.spans == [TextSpan(8..<11, TextFormat(isBold: true))])
        // Typing at the end of a bold word goes on in bold, before it does not.
        text.replace(11..<11, with: "s")
        text.replace(8..<8, with: "x")
        #expect(text.spans == [TextSpan(9..<13, TextFormat(isBold: true))])
        text.replace(10..<20, with: "")
        #expect(text.spans == [TextSpan(9..<10, TextFormat(isBold: true))])
        text.replace(0..<text.string.utf16.count, with: "New")
        #expect(text.spans == nil)
    }

    /// Code that sets the string, not knowing of looks, keeps them in place.
    @Test func looksFollowAStringSetByOthers() {
        var text = text
        text.set(\.isBold, true, in: 8..<13)
        var head = text, tail = text
        head.string = "One two th"
        #expect(head.spans == [TextSpan(8..<10, TextFormat(isBold: true))])
        tail.string = "three\nFour five"
        #expect(tail.spans == [TextSpan(0..<5, TextFormat(isBold: true))])
    }

    /// The first letter of a paragraph says how all of it is set.
    @Test func typingAtTheStartOfAParagraphKeepsItsList() {
        var text = text
        text.set(\.list, .bullet, in: 14..<15)
        text.replace(14..<14, with: "Now ")
        #expect(text.listMarkers == [14: "•"])
        text.replace(text.string.utf16.count..<text.string.utf16.count, with: "\nSix")
        #expect(text.listMarkers == [14: "•", 28: "•"])
        text.replace(14..<17, with: "Then")
        #expect(text.listMarkers == [14: "•", 29: "•"])
    }

    @Test func markersCountThroughAList() {
        var text = StyledText(string: "A\nB\n\nC\nD\nE", pointSizeFactor: 0.02)
        #expect(text.listMarkers.isEmpty)
        text.set(\.list, .number)
        text.set(\.list, TextList.none, in: 7..<8)      // D
        #expect(text.listMarkers == [0: "1.", 2: "2.", 5: "3.", 9: "1."])
        text.set(\.list, .bullet)
        #expect(text.listMarkers == [0: "•", 2: "•", 5: "•", 7: "•", 9: "•"])
    }

    @Test func survivesSavingAndPlainTextIsSavedAsBefore() throws {
        var text = text
        let plain = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        #expect(!plain.contains("spans") && !plain.contains("format") && !plain.contains("DropCap"))
        text.set(\.isItalic, true, in: 4..<7)
        text.set(\.lineSpacing, 1.5)
        text.hasDropCap = true
        #expect(try JSONDecoder().decode(StyledText.self, from: JSONEncoder().encode(text)) == text)
        // The style half carries the look of the box, not of single words.
        #expect(StyledText(string: "x", style: text.style).format?.lineSpacing == 1.5)
        #expect(StyledText(string: "x", style: text.style).hasDropCap == true)
    }

    @Test func fontsOfSingleWordsCountAsFontsOfTheBook() {
        var text = text
        text.set(\.fontName, "Georgia", in: 0..<3)
        var book = Book(title: "", presetID: "x", style: .standard)
        book.pages = [Page(origin: .template(id: "blank"), textSlots: [TextSlot(frame: .full, text: text)])]
        #expect(book.fontNames.contains("Georgia"))
    }
}
