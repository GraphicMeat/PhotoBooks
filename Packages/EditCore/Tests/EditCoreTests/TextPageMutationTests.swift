import Foundation
import PhotoBookCore
import Testing
@testable import EditCore

@Suite struct TextPageMutationTests {

    private let engine = BookEngine()
    private let preset = PresetLibrary.preset(id: "blurb-small-square")!
    private typealias Fixture = EditMutationsTests

    private func apply(_ roles: [TextRole], to pageID: UUID, in book: inout Book) {
        let layout = engine.textLayouts(for: pageID, in: book, preset: preset)
            .first { $0.textRoles == roles }!
        EditMutations.applyAlternative(in: &book, candidate: layout, pageID: pageID,
                                       pageSize: preset.trimSize)
    }

    private func page(_ id: UUID, in book: Book) -> Page { book.pages.first { $0.id == id }! }

    @Test func addTextPageInsertsAProtectedFullTextPageAfterThePage() {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        #expect(book.pages.map(\.id) == [Fixture.coverPageID, Fixture.page1ID, id, Fixture.page2ID])
        let slot = page(id, in: book).textSlots[0]
        #expect(page(id, in: book).textSlots.count == 1)
        #expect(slot.text.string.isEmpty && slot.isTopAligned == true)
        #expect(slot.isLocked)      // a rebuild must not swallow the page
    }

    @Test func addTextPageNeverSplitsASpread() {
        var book = Fixture.fixtureBook()
        let spreadID = UUID()
        book.pages[1].spreadID = spreadID; book.pages[1].half = .left
        book.pages[2].spreadID = spreadID; book.pages[2].half = .right
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        #expect(book.pages.last?.id == id)
    }

    @Test func writtenTextFollowsItsRoleBetweenLayouts() {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id,
                                  engine: engine, preset: preset)
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id,
                              text: StyledText(string: "Long story", fontName: "Georgia",
                                               pointSizeFactor: 0.03))
        apply([.title, .body], to: id, in: &book)
        #expect(page(id, in: book).textSlots.map(\.text.string) == ["", "Long story"])
        #expect(page(id, in: book).textSlots[1].text.fontName == "Georgia")
        // A title keeps its place next to photos too, and still names a chapter.
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id,
                              text: StyledText(string: "Rides", pointSizeFactor: 0.05))
        #expect(page(id, in: book).chapterTitle == "Rides")
        apply([.title, .body], to: id, in: &book)
        #expect(page(id, in: book).textSlots.map(\.text.string) == ["Rides", "Long story"])
    }

    @Test func captionMovedIntoABodyBoxTakesBodyStyle() {
        var book = Fixture.fixtureBook()
        EditMutations.addTextSlot(in: &book, pageID: Fixture.page1ID)
        apply([.body], to: Fixture.page1ID, in: &book)
        let page = page(Fixture.page1ID, in: book)
        #expect(page.textSlots[0].text.string == "Text")
        #expect(page.textSlots[0].text.style == TextRole.body.style(pageHeight: preset.trimSize.height))
        #expect(page.photoSlots.map(\.photoID) == [PhotoID(rawValue: "p2"), PhotoID(rawValue: "p3")])
    }

    @Test func deletePageReturnsPhotosToTheTray() {
        var book = Fixture.fixtureBook()
        EditMutations.deletePage(in: &book, pageID: Fixture.page1ID)
        #expect(book.pages.map(\.id) == [Fixture.coverPageID, Fixture.page2ID])
        #expect(EditMutations.unplacedPhotoIDs(in: book).contains(PhotoID(rawValue: "p2")))
    }

    @Test func deletePageLeavesCoverAndSpreadsAlone() {
        var book = Fixture.fixtureBook()
        book.pages[1].spreadID = UUID()
        let copy = book
        EditMutations.deletePage(in: &book, pageID: Fixture.coverPageID)
        EditMutations.deletePage(in: &book, pageID: Fixture.page1ID)
        #expect(book == copy)
    }

    @Test func contentsBoxStaysAContentsBoxInAnotherLayout() {
        var book = Fixture.fixtureBook()
        book.pages[1] = Page(id: Fixture.page1ID, origin: .template(id: "x"), textSlots: [
            TextSlot(frame: .full, text: StyledText(string: "1 Rides", pointSizeFactor: 0.02),
                     isTopAligned: true, isContents: true)])
        apply([.title, .body], to: Fixture.page1ID, in: &book)
        #expect(page(Fixture.page1ID, in: book).textSlots.map(\.isContents) == [nil, true])
    }

    // MARK: Fitting

    /// Half-em letters on 1.4 em lines.
    private func height(_ slot: TextSlot, _ width: Double) -> Double {
        let em = slot.text.pointSizeFactor * preset.trimSize.height
        return (Double(slot.text.string.count) * em * 0.45 / (width * preset.trimSize.width)).rounded(.up)
            * em * 1.4 / preset.trimSize.height
    }

    /// The fixture's page with its photos unlocked and a text layout applied.
    private func textPage(_ roles: [TextRole] = [.body]) -> Book {
        var book = Fixture.fixtureBook()
        for i in book.pages[1].photoSlots.indices { book.pages[1].photoSlots[i].isLocked = false }
        book.pages[1].textSlots = []
        apply(roles, to: Fixture.page1ID, in: &book)
        return book
    }

    private func write(_ letters: Int, in book: inout Book) {
        let slot = book.pages[1].textSlots.last!
        var text = slot.text
        text.string = String(repeating: "a", count: letters)
        EditMutations.setText(in: &book, slotID: slot.id, text: text)
        EditMutations.fitText(in: &book, pageID: Fixture.page1ID, engine: engine, preset: preset, height: height)
    }

    @Test(arguments: [[TextRole.body], [.title, .body]]) func longTextMovesPhotosAndKeepsSlots(roles: [TextRole]) {
        var book = textPage(roles)
        let before = book.pages[1]
        write(1300, in: &book)
        let after = book.pages[1]
        // Titled layouts are the tallest already: there the size may do it alone.
        if roles == [.body] { #expect(after.photoSlots.map(\.frame) != before.photoSlots.map(\.frame)) }
        #expect(after.photoSlots.map(\.id) == before.photoSlots.map(\.id))
        #expect(after.photoSlots.map(\.photoID) == before.photoSlots.map(\.photoID))
        #expect(after.textSlots.map(\.id) == before.textSlots.map(\.id))
        let text = after.textSlots.last!
        #expect(height(text, text.frame.width) <= text.frame.height + 1e-9)
    }

    /// Whatever style the page had: 220 words fit beside photos on a small
    /// square, 300 on larger books, with and without a title.
    @Test(arguments: ["blurb-standard-landscape", "blurb-small-square", "blurb-standard-portrait"], [1, 3, 4])
    func noTextIsCut(presetID: String, count: Int) {
        let preset = PresetLibrary.preset(id: presetID)!
        func height(_ slot: TextSlot, _ width: Double) -> Double {
            let em = slot.text.pointSizeFactor * preset.trimSize.height
            return (Double(slot.text.string.count) * em * 0.45 / (width * preset.trimSize.width)).rounded(.up)
                * em * 1.4 / preset.trimSize.height
        }
        var base = Book(title: "T", presetID: presetID, style: .standard)
        base.photoLibrary = (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "p\($0)"), source: .file(bookmark: Data()),
                     pixelWidth: $0.isMultiple(of: 2) ? 3000 : 2000, pixelHeight: $0.isMultiple(of: 2) ? 2000 : 3000)
        }
        let id = UUID()
        base.pages = [Page(id: id, origin: .template(id: "x"),
                           photoSlots: base.photoLibrary.map { PhotoSlot(frame: .full, photoID: $0.id) })]
        // Notes are for a few lines: their pages don't follow the text.
        for layout in engine.textLayouts(for: id, in: base, preset: preset) where !layout.textRoles.contains(.caption) {
            var book = base
            EditMutations.applyAlternative(in: &book, candidate: layout, pageID: id, pageSize: preset.trimSize)
            for (string, slot) in zip(["The Night Train", String(repeating: "a", count: presetID.contains("square") ? 1320 : 1800)].suffix(layout.textRoles.count),
                                      book.pages[0].textSlots) {
                var text = slot.text
                text.string = string
                EditMutations.setText(in: &book, slotID: slot.id, text: text)
            }
            EditMutations.fitText(in: &book, pageID: id, engine: engine, preset: preset, height: height)
            let text = book.pages[0].textSlots.last!
            #expect(height(text, text.frame.width) <= text.frame.height + 1e-9)
        }
    }

    @Test func handSizedTextStopsTheFit() {
        var book = textPage()
        var text = book.pages[1].textSlots[0].text
        text.pointSizeFactor *= 1.5
        EditMutations.setText(in: &book, slotID: book.pages[1].textSlots[0].id, text: text)
        #expect(book.pages[1].fitsText == false)
        let before = book.pages[1].photoSlots
        write(1100, in: &book)
        #expect(book.pages[1].photoSlots == before)
        #expect(book.pages[1].textSlots[0].text.pointSizeFactor == text.pointSizeFactor)

        book = textPage()
        EditMutations.setTextFrame(in: &book, slotID: book.pages[1].textSlots[0].id, frame: .full)
        #expect(book.pages[1].fitsText == false)
        EditMutations.setFitsText(in: &book, pageID: Fixture.page1ID, true)
        #expect(book.pages[1].fitsText == nil)
    }

    /// Text that is too long runs on over new pages, and no word goes missing.
    @Test func longTextContinuesOnNewPages() {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id, engine: engine, preset: preset)
        let words = (1...50).map { "word\($0)" }
        let slotID = page(id, in: book).textSlots[0].id
        EditMutations.setText(in: &book, slotID: slotID,
                              text: StyledText(string: words.joined(separator: " "), fontName: "Georgia", pointSizeFactor: 0.03))
        // Twenty words to a page.
        EditMutations.continueText(in: &book, pageID: id, engine: engine, preset: preset) { slot in
            let words = slot.text.string.split(separator: " ")
            return words.count <= 20 ? slot.text.string.utf16.count : words.prefix(20).joined(separator: " ").utf16.count + 1
        }
        let first = book.pages.firstIndex { $0.id == id }!
        let texts = book.pages[first...(first + 2)].map { $0.textSlots[0].text }
        #expect(texts.map { $0.string.split(separator: " ").count } == [20, 20, 10])
        #expect(texts.map(\.string).joined(separator: " ") == words.joined(separator: " "))
        #expect(texts.allSatisfy { $0.fontName == "Georgia" })
        #expect(book.pages[first + 3].id == Fixture.page2ID)
    }

    @Test func chapterTitleGoesInAFramedBoxOnTheRightHandPage() {
        var book = Fixture.fixtureBook()
        let spreadID = UUID(), id = UUID()
        book.pages[1].spreadID = spreadID; book.pages[1].half = .left
        book.pages[2].spreadID = spreadID; book.pages[2].half = .right
        EditMutations.addChapterTitle(in: &book, pageID: Fixture.page1ID, id: id, title: "Waltzer")
        #expect(book.pages[1].chapterTitle == nil && book.pages[2].chapterTitle == "Waltzer")
        #expect(book.pages[2].textSlots.last?.isBoxed == true)
        EditMutations.toggleTextFrame(in: &book, slotID: id)
        #expect(book.pages[2].textSlots.last?.isBoxed == nil)
        #expect(book.pages[2].chapterTitle == "Waltzer")
    }

    @Test func aBookStyleReachesItsTextButNotWhatWasSetByHand() {
        var book = Fixture.fixtureBook()
        let id = UUID(), title = UUID(), free = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id, engine: engine, preset: preset)
        EditMutations.addChapterTitle(in: &book, pageID: Fixture.page1ID, id: title, title: "Rides")
        EditMutations.addTextSlot(in: &book, pageID: Fixture.page2ID, id: free)
        let before = page(Fixture.page2ID, in: book)
        var body = book.style.text(.body, pageHeight: preset.trimSize.height)
        (body.fontName, body.alignment, body.colorHex) = ("Futura-Medium", .justified, "#B3261E")
        // One box in a color of its own keeps it.
        var own = page(id, in: book).textSlots[0].text
        own.colorHex = "#0000FF"
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id, text: own)
        EditMutations.setTextStyle(in: &book, role: .body, body)
        let text = page(id, in: book).textSlots[0].text
        #expect(text.fontName == "Futura-Medium" && text.alignment == .justified && text.colorHex == "#0000FF")
        #expect(page(Fixture.page1ID, in: book).textSlots.last?.text.fontName == TextRole.fontName)
        #expect(page(Fixture.page2ID, in: book) == before)
        // New pages start in it; a free box follows once it is set in a style.
        let next = UUID()
        EditMutations.addTextPage(in: &book, after: id, id: next, engine: engine, preset: preset)
        #expect(page(next, in: book).textSlots[0].text.style == body)
        EditMutations.setTextRole(in: &book, slotID: free, .heading)
        var heading = book.style.text(.heading, pageHeight: preset.trimSize.height)
        heading.tracking = 0.15
        EditMutations.setTextStyle(in: &book, role: .heading, heading)
        #expect(page(Fixture.page2ID, in: book).textSlots.last?.text.tracking == 0.15)
        #expect(page(Fixture.page2ID, in: book).chapterTitle == nil)
        EditMutations.setTextRole(in: &book, slotID: free, .title)
        #expect(page(Fixture.page2ID, in: book).chapterTitle == "Text")
    }

    @Test func notesAreCaptionsWithRoomAroundThem() {
        var book = Fixture.fixtureBook()
        for _ in 0..<2 { EditMutations.addNote(in: &book, pageID: Fixture.page1ID, id: UUID(), text: "ABOVE The ride") }
        let notes = page(Fixture.page1ID, in: book).textSlots.filter { $0.role == .caption }
        #expect(notes.count == 2 && notes[0].frame.maxX < notes[1].frame.x)
        #expect(notes.allSatisfy { !$0.isBody && $0.text.hasLeadIn == true && $0.isLocked })
        // Layouts with notes keep them apart from the text.
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id, engine: engine, preset: preset)
        apply([.caption, .caption], to: id, in: &book)
        #expect(page(id, in: book).textSlots.map(\.role) == [.caption, .caption])
    }

    /// Pages get two lines of a paragraph at least, not three lonely words,
    /// also in the middle of a long text.
    @Test(arguments: [500, 638, 690, 1300]) func continuedTextNeverLeavesAFewWordsAlone(fits: Int) {
        var book = Fixture.fixtureBook()
        let id = UUID()
        EditMutations.addTextPage(in: &book, after: Fixture.page1ID, id: id, engine: engine, preset: preset)
        let long = Array(repeating: "fairground", count: 60).joined(separator: " "), short = "A short one."   // 659 and 12
        let paragraphs = [long, short, long, long]
        EditMutations.setText(in: &book, slotID: page(id, in: book).textSlots[0].id,
                              text: StyledText(string: paragraphs.joined(separator: "\n\n"), pointSizeFactor: 0.03))
        let full = page(id, in: book).textSlots[0].frame.height
        EditMutations.continueText(in: &book, pageID: id, engine: engine, preset: preset) {
            // Core Text ends a line after a space, never inside a word.
            let text = $0.text.string, line = 1.4 * $0.text.pointSizeFactor
            let fits = fits - 66 * Int(((full - $0.frame.height) / line).rounded())
            return text.count <= fits ? text.count : text.prefix(fits).lastIndex(where: \.isWhitespace)!.utf16Offset(in: text) + 1
        }
        let pages = book.pages.flatMap(\.textSlots).filter(\.isBody).map(\.text.string)
        #expect(pages.count > 1)
        for text in pages {
            for end in [text.components(separatedBy: "\n").first!, text.components(separatedBy: "\n").last!] {
                #expect(end.count >= 60 || end == short, "\(end)")
            }
        }
        #expect(pages.joined(separator: " ").split(whereSeparator: \.isWhitespace)
                == paragraphs.joined(separator: " ").split(whereSeparator: \.isWhitespace))
    }

    /// Written after the layout was picked: the photo moves up to the text.
    @Test func pageWithNotesClosesUpAroundItsText() throws {
        var book = Book(title: "T", presetID: preset.id, style: .standard)
        book.photoLibrary = [PhotoRef(id: PhotoID(rawValue: "p"), source: .file(bookmark: Data()), pixelWidth: 3000, pixelHeight: 2000)]
        let id = UUID()
        book.pages = [Page(id: id, origin: .template(id: "x"), photoSlots: [PhotoSlot(frame: .full, photoID: PhotoID(rawValue: "p"))])]
        apply([.body, .caption, .caption], to: id, in: &book)
        let before = page(id, in: book)
        var text = before.textSlots[0].text
        text.string = "A few lines."
        EditMutations.setText(in: &book, slotID: before.textSlots[0].id, text: text)
        EditMutations.fitText(in: &book, pageID: id, engine: engine, preset: preset) { _, _ in 0.1 }
        let after = page(id, in: book)
        #expect(after.photoSlots[0].frame.y < before.photoSlots[0].frame.y - 0.05)
        #expect(after.textSlots[0].frame.maxY < after.photoSlots[0].frame.y)
        #expect(after.textSlots.dropFirst().map(\.frame) == before.textSlots.dropFirst().map(\.frame))
    }

    /// Three boxes placed by hand, as on a page the user filled with "Add Text".
    @Test func layoutsForSeveralTextsKeepThemAll() {
        let preset = PresetLibrary.preset(id: "blurb-standard-portrait")!
        var base = Fixture.fixtureBook()
        base.presetID = preset.id
        let id = Fixture.page1ID
        let strings = ["A note of some length, set small, about the photo on the page before.", "Rides", "And a line below it."]
        base.pages[1].photoSlots = []
        base.pages[1].textSlots = zip(strings, [0.015, 0.05, 0.02]).map {
            TextSlot(frame: .full, text: StyledText(string: $0, pointSizeFactor: $1), isLocked: true)
        }
        let layouts = engine.textLayouts(for: id, in: base, preset: preset)
        #expect(layouts.count >= 5)
        for layout in layouts {
            var book = base
            EditMutations.applyAlternative(in: &book, candidate: layout, pageID: id, pageSize: preset.trimSize)
            #expect(Set(page(id, in: book).textSlots.map(\.text.string)) == Set(strings))
            // The largest text is the title.
            if let title = page(id, in: book).textSlots.first(where: { $0.isTitle == true }) { #expect(title.text.string == "Rides") }
        }
    }

    /// A caption and a long text, in both orders: whichever layout is picked,
    /// each text gets a box it fits in.
    @Test(arguments: [true, false], [35, 60, 75]) func everyLayoutShowsTheWholeText(noteFirst: Bool, length: Int) {
        let preset = PresetLibrary.preset(id: "blurb-standard-landscape")!, size = preset.trimSize
        var base = Fixture.fixtureBook()
        base.presetID = preset.id
        let id = Fixture.page1ID, photo = base.photoLibrary[0].id
        let body = TextSlot(frame: .full, text: StyledText(string: String(repeating: "On a straight road you see. ", count: length),
                                                           style: base.style.text(.body, pageHeight: size.height)), isLocked: true, isTopAligned: true)
        for role in [TextRole.caption, .heading, nil] {
            let note = TextSlot(frame: .full, text: StyledText(string: "A note about the road", pointSizeFactor: 0.015), isLocked: true,
                                isTopAligned: role == nil ? nil : true, role: role)
            base.pages[1].photoSlots = [PhotoSlot(frame: .full, photoID: photo)]
            base.pages[1].textSlots = noteFirst ? [note, body] : [body, note]
            /// Letters half as wide as high, lines 1.4 apart.
            func height(_ slot: TextSlot, _ width: Double) -> Double {
                let points = slot.text.pointSizeFactor * size.height * 72
                let perLine = max(1, (width * size.width * 72 / (points * 0.5)).rounded(.down))
                return (Double(slot.text.string.count) / perLine).rounded(.up) * points * 1.4 / (size.height * 72)
            }
            let layouts = engine.textLayouts(for: id, in: base, preset: preset, height: height)
            #expect(layouts.count >= 3)
            // The photo comes on either side of the text.
            let beside = layouts.filter { $0.photoSlotFrames[0].y < $0.textSlotFrames[0].maxY && $0.textSlotFrames[0].y < $0.photoSlotFrames[0].maxY }
            #expect(beside.contains { $0.photoSlotFrames[0].x < $0.textSlotFrames[0].x })
            #expect(beside.contains { $0.photoSlotFrames[0].x > $0.textSlotFrames[0].x })
            for layout in layouts {
                var book = base
                EditMutations.applyAlternative(in: &book, candidate: layout, pageID: id, pageSize: size)
                EditMutations.fitText(in: &book, pageID: id, engine: engine, preset: preset, movesPhotos: false, height: height)
                // Picking one leaves others to pick from.
                #expect(engine.textLayouts(for: id, in: book, preset: preset, height: height).count >= 2)
                let slots = page(id, in: book).textSlots
                #expect(Set(slots.map(\.text.string)).isSuperset(of: [note.text.string, body.text.string]))
                for slot in slots where slot.isBody {
                    #expect(height(slot, slot.frame.width) <= slot.frame.height + 1e-9, "\(layout.textRoles) \(layout.textSlotFrames)")
                }
            }
        }
    }

    @Test func newTextBoxesNeverHideEachOther() {
        var book = Fixture.fixtureBook()
        for _ in 0..<7 { EditMutations.addTextSlot(in: &book, pageID: Fixture.page1ID) }
        let frames = page(Fixture.page1ID, in: book).textSlots.map(\.frame)
        #expect(frames.allSatisfy { $0.y >= 0 && $0.maxX <= 1 && $0.maxY <= 1 })
        // Free places first; on a full page a little off the others.
        #expect(Set(frames.prefix(5).map { Int($0.y * 100) }).count == 5)
        for (a, b) in zip(frames.prefix(5).sorted { $0.y < $1.y }, frames.prefix(5).sorted { $0.y < $1.y }.dropFirst()) { #expect(a.maxY <= b.y) }
        #expect(Set(frames.map { "\($0.x) \($0.y)" }).count == 7)
    }

    /// Bold, lists and spacing go with a style too; single words keep their own look.
    @Test func textStylesCarryTheirFormat() {
        var book = Book(title: "", presetID: PresetLibrary.all()[0].id, style: .standard)
        let height = PresetLibrary.all()[0].trimSize.height
        var text = StyledText(string: "One two", style: book.style.text(.caption, pageHeight: height)), own = text
        text.set(\.isItalic, true, in: 0..<3)
        own.set(\.lineSpacing, 3)
        book.pages = [Page(origin: .template(id: "blank"), textSlots: [
            TextSlot(frame: .full, text: text, isTopAligned: true, role: .caption),
            TextSlot(frame: .full, text: own, isTopAligned: true, role: .caption),
        ])]
        var style = book.style.text(.caption, pageHeight: height)
        style.formatting.isBold = true
        style.formatting.lineSpacing = 1.5
        EditMutations.setTextStyle(in: &book, role: .caption, style)
        let slots = book.pages[0].textSlots
        #expect(slots[0].text.format == style.format && slots[0].text.format(at: 0).isItalic == true)
        #expect(slots[1].text.format?.isBold == true && slots[1].text.format?.lineSpacing == 3)
    }
}
