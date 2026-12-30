import Foundation
import Testing
@testable import PhotoBookCore

@Suite struct StarterTemplateTests {

    private let engine = BookEngine()
    private let templates = StarterTemplate.all

    private func photos(_ count: Int, chapter: (Int) -> String? = { _ in nil }) -> [PhotoRef] {
        (0..<count).map {
            PhotoRef(id: PhotoID(rawValue: "p\($0)"), source: .file(bookmark: Data()),
                     pixelWidth: $0.isMultiple(of: 3) ? 3000 : 4500, pixelHeight: $0.isMultiple(of: 3) ? 4500 : 3000,
                     captureDate: Date(timeIntervalSinceReferenceDate: Double($0) * 3600), chapter: chapter($0))
        }
    }

    private func book(_ template: StarterTemplate, _ photos: [PhotoRef], preset: String = "generic-portrait-23x27",
                      title: String = "Our Book") -> Book {
        engine.makeBook(title: title, photos: photos, preset: PresetLibrary.preset(id: preset)!, template: template,
                        seed: 7, contentsTitle: "Contents")
    }

    private func texts(_ book: Book) -> [TextSlot] { book.pages.flatMap(\.textSlots) }

    @Test func atLeastTwentyTemplatesThatLookDifferent() {
        #expect(templates.count >= 20)
        #expect(Set(templates.map(\.id)).count == templates.count)
        #expect(Set(templates.map(\.name)).count == templates.count)
        #expect(Set(templates.map { [$0.fonts.joined(), $0.accent, $0.paper].joined() }).count == templates.count)
        // Their pages differ too, not only fonts and colors.
        #expect(Set(templates.map { ($0.section + $0.photos).joined() }).count == templates.count)
    }

    @Test func everyFontIsOnTheDeviceOrInGoogleFonts() {
        for font in Set(templates.flatMap(\.fonts)) {
            #expect(StarterTemplate.systemFonts.contains(font) != (StarterTemplate.googleFonts[font] != nil), "\(font)")
        }
        #expect(templates.count { $0.fonts.allSatisfy(StarterTemplate.systemFonts.contains) } >= 12)
    }

    @Test func everyGroupHasAChoice() {
        for group in StarterTemplate.Group.allCases {
            #expect(templates.count { $0.group == group } >= 5, "\(group)")
        }
    }

    @Test func googleFamiliesHaveOnePageEach() {
        let names = ["LibreFranklin-Regular", "Georgia", "Anton-Regular", "LibreFranklin-ExtraBold"]
        #expect(StarterTemplate.googleFamilies(of: names).map(\.name) == ["Anton", "Libre Franklin"])
        #expect(StarterTemplate.googleFamilies(of: names).map(\.page.absoluteString)
            == ["https://fonts.google.com/specimen/Anton", "https://fonts.google.com/specimen/Libre+Franklin"])
        #expect(StarterTemplate.googleFamilies(of: ["Georgia"]).isEmpty)
    }

    /// The look into a design shows its kinds of pages, however few photos there are.
    @Test(arguments: [1, 3, 200])
    func showcaseShowsEveryKindOfPageOnce(count: Int) {
        for template in templates {
            let (book, openings) = engine.showcase(title: "Our Book", photos: photos(count), preset: PresetLibrary.preset(id: "generic-portrait-23x27")!,
                                                   template: template, photoOrder: .newestFirst, contentsTitle: "Contents")
            #expect(openings.first?.map(\.role) == [.cover], "\(template.id)")
            let units = Set(template.front + template.section + template.photos)
            #expect(openings.count == units.count + 1, "\(template.id): \(openings.count) of \(units.count + 1)")
            let pairs = openings.dropFirst()
            let kinds = pairs.map { pair in pair.map { "\($0.origin)" }.joined() }
            #expect(pairs.allSatisfy { $0.count == 2 }, "\(template.id)")
            #expect(Set(kinds).count == kinds.count, "\(template.id)")
            #expect(openings[1].contains { !$0.photoSlots.isEmpty }, "\(template.id)")
            #expect(openings.joined().contains { $0.chapterTitle != nil }, "\(template.id)")
            #expect(openings.joined().flatMap(\.photoSlots).allSatisfy { $0.photoID != nil }, "\(template.id)")
            // Newest first, as the book will be.
            #expect(book.pages.flatMap(\.photoSlots).first?.photoID == PhotoID(rawValue: "p\(count - 1)"), "\(template.id)")
        }
    }

    /// Every template works on every size, with many photos, few, or none.
    @Test(arguments: PresetLibrary.all().map(\.id), [0, 1, 2, 5, 13, 60])
    func everyTemplateFillsEverySize(preset: String, count: Int) {
        for template in templates {
            let photos = photos(count), book = book(template, photos, preset: preset)
            let name = "\(template.id) \(preset) \(count)"
            #expect(book.pages.first?.role == .cover, "\(name)")
            #expect((book.pages.count - 1).isMultiple(of: 2), "\(name)")
            #expect(book.hasContents && book.hasChapters, "\(name)")
            // Each photo once inside the book, none left out, no hole.
            let interior = book.pages.filter { $0.role == .standard }
            let placed = interior.filter { $0.spreadID == nil }.flatMap(\.photoSlots).map(\.photoID)
                + book.spreads.flatMap(\.photoSlots).map(\.photoID)
            if count > 0 {
                #expect(placed.compactMap { $0 }.sorted { $0.rawValue < $1.rawValue }
                    == photos.map(\.id).sorted { $0.rawValue < $1.rawValue }, "\(name)")
                #expect(placed.allSatisfy { $0 != nil }, "\(name)")
            } else {
                #expect(placed.count > 5, "\(name)")
            }
            for (i, page) in book.pages.enumerated() {
                for frame in page.photoSlots.map(\.frame) + page.textSlots.map(\.frame) {
                    #expect(frame.x > -1e-9 && frame.y > -1e-9 && frame.maxX < 1 + 1e-9 && frame.maxY < 1 + 1e-9
                        && frame.width > 0 && frame.height > 0, "\(name) page \(i)")
                }
                // A two-page photo needs facing pages.
                if page.half == .left { #expect(!i.isMultiple(of: 2), "\(name) page \(i)") }
            }
        }
    }

    @Test func sampleTextIsMarkedUntilTheUserChangesIt() {
        for template in templates {
            var book = book(template, photos(20))
            let samples = texts(book).filter { $0.isContents != true && !["Our Book", "OUR BOOK", "Contents", "CONTENTS"].contains($0.text.string) }
            #expect(samples.count > 3 && samples.allSatisfy(\.isPlaceholder), "\(template.id)")
            #expect(texts(book).contains { !$0.isPlaceholder })
            #expect(samples.contains { $0.styleRole == .body && $0.text.string.lowercased().hasPrefix("lorem ipsum") }, "\(template.id)")
            let p = book.pages.firstIndex { $0.textSlots.contains(where: \.isPlaceholder) }!
            let s = book.pages[p].textSlots.firstIndex(where: \.isPlaceholder)!
            book.pages[p].textSlots[s].text.string = "Mine"
            #expect(!book.pages[p].textSlots[s].isPlaceholder)
        }
    }

    @Test func wideCropsKeepMoreOfTheTop() {
        let crops = templates.map { book($0, photos(20)) }.flatMap { $0.spreads.flatMap(\.photoSlots).map(\.crop) + $0.pages.flatMap(\.photoSlots).map(\.crop) }
        #expect(crops.contains { $0.height < 0.9 })
        #expect(crops.allSatisfy { $0.height > 0.999 || $0.y < 1 - $0.maxY })
    }

    @Test func placeholderSurvivesSaving() throws {
        let book = book(templates[0], photos(20))
        #expect(try BookSerializer.decode(BookSerializer.encode(book)) == book)
        #expect(self.book(templates[0], photos(20)) == book)          // same seed, same book
    }

    @Test func bookKnowsItsFonts() {
        for template in templates {
            #expect(book(template, photos(20)).fontNames == Set(template.fonts), "\(template.id)")
        }
    }

    @Test func foldersNameTheChapters() {
        for template in templates {
            let book = book(template, photos(24) { $0 < 12 ? "Rides" : "Stalls" })
            #expect(book.pages.compactMap(\.chapterTitle).map { $0.lowercased() } == ["rides", "stalls"], "\(template.id)")
            #expect(texts(book).filter { $0.isTitle == true && $0.text.string.lowercased() == "rides" }.allSatisfy { !$0.isPlaceholder })
        }
    }

    @Test func titleWithoutANameIsASample() {
        let book = book(templates[0], photos(3), title: "")
        #expect(book.pages[0].textSlots[0].isPlaceholder)
    }

    /// The book's text styles are the template's, so Text Styles changes them all.
    @Test func textFollowsTheBooksStyles() {
        for template in templates {
            let book = book(template, photos(20)), height = 10.6299
            #expect(Set(book.style.textStyles!.keys) == Set(TextRole.allCases.map(\.rawValue)))
            for slot in texts(book) where slot.styleRole == .body || slot.styleRole == .caption {
                #expect(slot.text.fontName == book.style.text(slot.styleRole!, pageHeight: height).fontName, "\(template.id)")
            }
        }
    }

    @Test func textStandsOutFromItsPage() {
        func light(_ hex: String) -> Double {
            let v = Int(hex.dropFirst(), radix: 16)!
            let c = [v >> 16, v >> 8 & 255, v & 255].map { c -> Double in
                let c = Double(c) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }
        for template in templates {
            let book = book(template, photos(40))
            for page in book.pages {
                let paper = light(book.backgroundHex(of: page))
                for slot in page.textSlots where !page.photoSlots.contains(where: { $0.frame.y < slot.frame.maxY && $0.frame.maxY > slot.frame.y
                    && $0.frame.x < slot.frame.maxX && $0.frame.maxX > slot.frame.x }) {
                    let ink = light(slot.text.colorHex), paper = slot.isBoxed == true ? 1 : paper
                    let contrast = (max(ink, paper) + 0.05) / (min(ink, paper) + 0.05)
                    #expect(contrast >= (slot.styleRole == .body || slot.styleRole == .caption ? 4.5 : 3), "\(template.id) \(slot.text.string.prefix(20)) \(contrast)")
                }
            }
        }
    }
}
