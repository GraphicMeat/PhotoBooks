import Foundation

/// A finished book design to start from: fonts, colors, footer and a sequence
/// of pages with sample text. Data-driven: a new design is a new entry in
/// starter-templates.json, no code changes.
public struct StarterTemplate: Decodable, Sendable, Identifiable {
    /// What to look under for a design.
    public enum Group: String, CaseIterable, Decodable, Sendable {
        case quiet, classic, modern, bold, dark, colorful, vintage, stories, grids
    }

    public let id: String
    public let name: String
    public let group: Group
    public let paper: String, ink: String, accent: String, dark: String
    /// Text on a page in the accent or dark color.
    let onColor: String
    /// Text in a white framed box, where `ink` is too light for it.
    let box: String?
    let styles: [String: Style]
    let footer: FooterStyle
    let cover: String
    /// Units of two facing pages ("left+right") or one two-page photo. A
    /// chapter opens with `section`, then `photos` repeat until all are placed.
    let front: [String], section: [String], photos: [String]

    struct Style: Decodable, Sendable {
        var font: String
        var points: Double
        var color: String
        var align: TextAlignment
        var tracking: Double?
        var isRuled: Bool?
        var hasLeadIn: Bool?
        /// How wide the font runs against an ordinary one, to estimate what fits.
        var width: Double?
        /// The font's own line height in ems, for one taller than the usual 1.15.
        var line: Double?
        /// Sample text and titles are typed in capitals.
        var isCaps: Bool?
    }

    struct Layout: Decodable, Sendable {
        struct Photo: Decodable, Sendable {
            var frame: [Double]
            /// Where the whole, uncropped photo stands in its frame; nil = it fills the frame.
            var fit: [Double]?
        }
        struct Text: Decodable, Sendable {
            /// A `TextRole`, "display" for a title that names no chapter, or "contents".
            var role: String
            var frame: [Double]
            /// nil = as much lorem ipsum as the box holds.
            var text: String?
            var scale: Double?
            var color: String?
            var boxed: Bool?
            var lead: String?
            var words: Int?
        }
        var photos: [Photo]?
        var texts: [Text]?
        var background: String?
        var wide: Bool?
        /// The pages to use instead when there are no photos left for this one.
        var `else`: [String]?
    }

    private struct File: Decodable {
        var systemFonts: Set<String>
        var googleFonts: [String: String]
        var layouts: [String: Layout]
        var templates: [StarterTemplate]
    }

    private static let file: File = {
        guard let url = Bundle.module.url(forResource: "starter-templates", withExtension: "json") else {
            fatalError("PhotoBookCore: starter-templates.json missing from bundle resources")
        }
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        } catch {
            fatalError("PhotoBookCore: starter-templates.json is invalid: \(error)")
        }
    }()

    public static var all: [StarterTemplate] { file.templates }
    /// PostScript names that come with every Mac, iPhone and iPad.
    static var systemFonts: Set<String> { file.systemFonts }
    /// PostScript name → what Google Fonts' CSS API calls the font.
    public static var googleFonts: [String: String] { file.googleFonts }

    /// The families among `fonts` that come from Google Fonts, with their pages there.
    /// All are under the SIL Open Font License; check that before adding one.
    public static func googleFamilies(of fonts: some Sequence<String>) -> [(name: String, page: URL)] {
        Set(fonts.compactMap { googleFonts[$0]?.prefix { $0 != ":" } }).sorted().map { name in
            (String(name), URL(string: "https://fonts.google.com/specimen/" + name.replacing(" ", with: "+"))!)
        }
    }
    static var layouts: [String: Layout] { file.layouts }

    /// PostScript names of all fonts of the design.
    public var fonts: [String] { Set(styles.values.map(\.font)).sorted() }

    /// The font of the titles, to show the design's name in.
    public var titleFont: String { styles["title"]!.font }

    func color(_ name: String) -> String {
        switch name {
        case "paper": paper
        case "accent": accent
        case "dark": dark
        case "ink": ink
        default: name
        }
    }

    /// The design as the book's own style, which the user can change from there.
    func bookStyle(photoOrder: PhotoOrder, pageSize: SizeInches) -> BookStyle {
        var book = BookStyle.standard
        book.backgroundColorHex = paper
        book.defaultFontName = titleFont
        book.photoOrder = photoOrder
        book.footer = footer
        book.textStyles = styles.reduce(into: [:]) { result, entry in
            let style = entry.value
            // A small book gets smaller titles; text stays at a size to read.
            let isTitle = entry.key == TextRole.title.rawValue || entry.key == TextRole.heading.rawValue
            let scale = isTitle ? min(1, pageSize.height / 10, pageSize.width / 8) : 1
            result[entry.key] = TextStyle(fontName: style.font, pointSizeFactor: style.points * scale / (pageSize.height * 72),
                                          colorHex: color(style.color), alignment: style.align, tracking: style.tracking,
                                          isRuled: style.isRuled, hasLeadIn: style.hasLeadIn)
        }
        return book
    }
}

extension Book {
    /// PostScript names of all fonts in the book.
    public var fontNames: Set<String> {
        let slots = (pages + (backCover.map { [$0] } ?? [])).flatMap(\.textSlots)
        var names = Set(slots.map(\.text.fontName))
        names.formUnion(slots.flatMap { $0.text.spans ?? [] }.compactMap(\.format.fontName))
        names.formUnion((style.textStyles ?? [:]).values.map(\.fontName))
        names.formUnion([style.defaultFontName, spineStyle?.fontName ?? ""])
        return names.subtracting([""])
    }
}

extension BookEngine {

    /// A book in a finished design, its text boxes full of sample text. Photos
    /// go in by date, chapter by chapter where they have folders; without
    /// photos the design keeps empty places for them.
    public func makeBook(title: String, photos: [PhotoRef], preset: PrintPreset, template: StarterTemplate,
                         photoOrder: PhotoOrder = .oldestFirst, seed: UInt64, contentsTitle: String) -> Book {
        let style = template.bookStyle(photoOrder: photoOrder, pageSize: preset.trimSize)
        var book = Book(title: title, presetID: preset.id, style: style)
        book.photoLibrary = photos
        var refs = PhotoAnalyzer.analyze(photos, order: photoOrder).map(\.ref)
        // Folders stay together, in the order of their first photos.
        let folders = refs.reduce(into: [String?]()) { if !$0.contains($1.chapterTitle) { $0.append($1.chapterTitle) } }
        refs = folders.flatMap { folder in refs.filter { $0.chapterTitle == folder } }

        var builder = StarterBuilder(template: template, page: preset.trimSize, style: style, title: title,
                                     contentsTitle: contentsTitle, ids: DeterministicIDGenerator(seed: seed),
                                     isEmpty: refs.isEmpty)
        builder.cover(refs)
        builder.photos = refs[...]
        for unit in template.front { builder.add(unit) }

        let rest = Array(builder.photos)
        var chapters: [(name: String?, photos: ArraySlice<PhotoRef>)]
        if folders.contains(where: { $0 != nil }) {
            chapters = folders.map { folder in (folder, rest.filter { $0.chapterTitle == folder }[...]) }
        } else {
            let count = refs.isEmpty ? 2 : min(4, max(1, rest.count / 8))
            chapters = (0..<count).map { (nil, rest[rest.count * $0 / count ..< rest.count * ($0 + 1) / count]) }
        }
        for chapter in chapters { builder.addChapter(chapter.name, chapter.photos) }

        book.pages = builder.pages
        book.spreads = builder.spreads
        if let last = refs.last, refs.count > 1, builder.coverIsPhoto { book.backCover = builder.backCover(last) }
        book.refreshContents()
        return book
    }

    /// A look into a design before the book is made: the cover, then facing
    /// pages, each kind once. Few photos repeat, so that every kind has some.
    public func showcase(title: String, photos: [PhotoRef], preset: PrintPreset, template: StarterTemplate,
                         photoOrder: PhotoOrder, contentsTitle: String) -> (book: Book, openings: [[Page]]) {
        let first = PhotoAnalyzer.analyze(photos, order: photoOrder).prefix(80).map(\.ref)
        let style = template.bookStyle(photoOrder: photoOrder, pageSize: preset.trimSize)
        var builder = StarterBuilder(template: template, page: preset.trimSize, style: style, title: title,
                                     contentsTitle: contentsTitle, ids: DeterministicIDGenerator(seed: 0), isEmpty: first.isEmpty)
        builder.cover(first)
        builder.addEveryKind(first.isEmpty ? [] : (0..<80).map { first[$0 % first.count] })
        var book = Book(title: title, presetID: preset.id, style: style)
        (book.photoLibrary, book.pages, book.spreads) = (first, builder.pages, builder.spreads)
        book.refreshContents()
        return (book, [[book.pages[0]]] + stride(from: 1, to: book.pages.count - 1, by: 2).map { Array(book.pages[$0...$0 + 1]) })
    }
}

private struct StarterBuilder {
    let template: StarterTemplate
    let page: SizeInches
    let style: BookStyle
    let title: String
    let contentsTitle: String
    var ids: DeterministicIDGenerator
    /// True for a book without photos: places for them stay empty.
    let isEmpty: Bool

    var photos: ArraySlice<PhotoRef> = []
    var pages: [Page] = []
    var spreads: [Spread] = []
    var coverIsPhoto = false
    private var chapter = 0
    private var chapterName: String?
    private var nextUnit = 0

    private static let chapterNames = ["Lorem ipsum", "Dolor sit amet", "Consectetur elit", "Sed do eiusmod"]
    private static let lorem = """
        Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore \
        magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo \
        consequat. Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur. \
        Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum.
        """.split(separator: " ")

    init(template: StarterTemplate, page: SizeInches, style: BookStyle, title: String, contentsTitle: String,
         ids: DeterministicIDGenerator, isEmpty: Bool) {
        (self.template, self.page, self.style, self.title) = (template, page, style, title)
        (self.contentsTitle, self.ids, self.isEmpty) = (contentsTitle, ids, isEmpty)
    }

    private func layout(_ name: String) -> StarterTemplate.Layout { StarterTemplate.layouts[name]! }

    // MARK: Pages

    /// The first photo is on the cover, and in the book as well.
    mutating func cover(_ refs: [PhotoRef]) {
        var name = template.cover
        if refs.isEmpty, let other = layout(name).else { name = other[0] }
        let layout = layout(name)
        coverIsPhoto = layout.background == nil
        photos = refs.prefix(1)
        var cover = makePage(name, layout)
        cover.role = .cover
        // A color of its own, so an empty place shows it instead of gray.
        if !coverIsPhoto { cover.backgroundColorHex = template.color(layout.background!) }
        pages.append(cover)
    }

    mutating func backCover(_ photo: PhotoRef) -> Page {
        Page(id: ids.next(), role: .backCover, origin: .template(id: "backcover-hero"),
             photoSlots: [PhotoSlot(id: ids.next(), frame: .full, photoID: photo.id,
                                    crop: GutterSafeCrop.centered(photoAspect: photo.aspectRatio, slotAspect: page.aspectRatio))])
    }

    mutating func addChapter(_ name: String?, _ photos: ArraySlice<PhotoRef>) {
        self.photos = photos
        chapterName = name
        chapter += 1
        for unit in template.section { add(unit) }
        if isEmpty {
            for unit in template.photos.prefix(3) { add(unit) }
            return
        }
        // Each chapter goes on in the design's sequence where the last one stopped.
        while !self.photos.isEmpty {
            let units = template.photos.indices.map { template.photos[(nextUnit + $0) % template.photos.count] }
            guard let step = units.firstIndex(where: { (1...self.photos.count).contains(needs($0)) }) else { break }
            add(units[step])
            nextUnit += step + 1
        }
        while !self.photos.isEmpty { addPage("rest-\(min(6, self.photos.count))") }
        // Chapters start on a left-hand page.
        if pages.count.isMultiple(of: 2) { addPage("quote-low") }
    }

    /// One chapter in which nothing comes twice, for a look into the design.
    mutating func addEveryKind(_ photos: [PhotoRef]) {
        self.photos = photos[...]
        chapter = 1
        var units: [String] = []
        // Photo pages first: the front matter is mostly plain paper.
        for unit in template.photos + template.section + template.front where !units.contains(unit) { units.append(unit) }
        for unit in units { add(unit) }
    }

    private func needs(_ unit: String) -> Int {
        unit.split(separator: "+").reduce(0) { $0 + (layout(String($1)).photos?.count ?? 0) }
    }

    mutating func add(_ unit: String) {
        for name in unit.split(separator: "+") { addPage(String(name)) }
    }

    private mutating func addPage(_ name: String) {
        let layout = layout(name)
        if !isEmpty, let needed = layout.photos?.count, photos.count < needed {
            for other in layout.else ?? ["blank"] { addPage(other) }
        } else if layout.wide == true {
            addSpread(name, layout)
        } else {
            pages.append(makePage(name, layout))
        }
    }

    private mutating func makePage(_ name: String, _ layout: StarterTemplate.Layout) -> Page {
        var result = Page(id: ids.next(), origin: .template(id: "starter-\(name)"))
        for place in layout.photos ?? [] {
            let photo = photos.popFirst(), frame = frame(of: place, photo, pageAspect: page.aspectRatio)
            result.photoSlots.append(PhotoSlot(id: ids.next(), frame: frame, photoID: photo?.id,
                                               crop: crop(photo, frame, pageAspect: page.aspectRatio)))
        }
        result.textSlots = (layout.texts ?? []).map { makeText($0, frame: rect($0.frame), background: layout.background) }
        if let background = layout.background, background != "paper" { result.backgroundColorHex = template.color(background) }
        // The design stays as it is when the user writes; long text warns.
        if !result.textSlots.isEmpty { result.fitsText = false }
        return result
    }

    private mutating func addSpread(_ name: String, _ layout: StarterTemplate.Layout) {
        let id = ids.next(), aspect = page.aspectRatio * 2, origin = LayoutOrigin.template(id: "starter-\(name)")
        var slotIDs = Spread.slotIDGenerator(for: id)
        let slots = (layout.photos ?? []).map { place -> SpreadPhotoSlot in
            let photo = photos.popFirst(), frame = frame(of: place, photo, pageAspect: aspect)
            let safe = photo.flatMap {
                GutterSafeCrop.crop(slotFrame: frame, photoAspect: $0.aspectRatio, spreadAspect: aspect, salientCenter: $0.salientCenter)
            }
            return SpreadPhotoSlot(id: slotIDs.next(), frame: frame, photoID: photo?.id,
                                   crop: safe ?? crop(photo, frame, pageAspect: aspect))
        }
        let spread = Spread(id: id, origin: origin, photoSlots: slots), halves = spread.slice()
        spreads.append(spread)
        for (half, sliced) in [(SpreadHalf.left, halves.left), (.right, halves.right)] {
            let start = half == .left ? 0 : 0.5
            let texts = (layout.texts ?? []).filter { ($0.frame[0] >= 0.5) == (half == .right) }.map { text -> TextSlot in
                var frame = rect(text.frame)
                frame.x = (frame.x - start) * 2
                frame.width *= 2
                return makeText(text, frame: frame, background: nil)
            }
            var result = Page(id: ids.next(), origin: origin, photoSlots: sliced.photoSlots, textSlots: texts,
                              spreadID: id, half: half)
            if !texts.isEmpty { result.fitsText = false }
            pages.append(result)
        }
    }

    // MARK: Photos

    private func rect(_ v: [Double]) -> NormRect { NormRect(x: v[0], y: v[1], width: v[2], height: v[3]) }

    /// The place itself, or the largest box in it with the photo's own shape.
    private func frame(of place: StarterTemplate.Layout.Photo, _ photo: PhotoRef?, pageAspect: Double) -> NormRect {
        let frame = rect(place.frame)
        guard let fit = place.fit, let photo else { return frame }
        let shape = photo.aspectRatio / pageAspect        // width for height, in shares of the page
        let width = min(frame.width, frame.height * shape), height = width / shape
        return NormRect(x: frame.x + (frame.width - width) * fit[0], y: frame.y + (frame.height - height) * fit[1],
                        width: width, height: height)
    }

    /// Faces are mostly above the middle, so more goes at the bottom than at the top.
    private func crop(_ photo: PhotoRef?, _ frame: NormRect, pageAspect: Double) -> NormRect {
        guard let photo else { return .full }
        var crop = GutterSafeCrop.centered(photoAspect: photo.aspectRatio, slotAspect: frame.aspectRatio * pageAspect)
        crop.y *= 0.7
        return crop
    }

    // MARK: Text

    private mutating func makeText(_ spec: StarterTemplate.Layout.Text, frame: NormRect, background: String?) -> TextSlot {
        let isContents = spec.role == "contents", isDisplay = spec.role == "display"
        let role = isContents ? TextRole.body : isDisplay ? .title : TextRole(rawValue: spec.role)!
        let design = template.styles[role.rawValue]!
        var text = StyledText(string: "", style: style.text(role, pageHeight: page.height))
        text.pointSizeFactor *= spec.scale ?? 1
        if isContents { text.alignment = .leading }
        // Large display text stands without a line under it.
        if (spec.scale ?? 1) > 1.4 { text.isRuled = nil }
        if spec.boxed == true {
            text.alignment = .center
            if let box = template.box { text.colorHex = box }
        } else if let color = spec.color {
            text.colorHex = template.color(color)
        } else if background == "accent" || background == "dark" {
            text.colorHex = background == "dark" ? "#FFFFFF" : template.onColor
        }

        var isSample = true
        switch spec.text {
        case "@book"?:
            (text.string, isSample) = title.isEmpty ? ("Lorem ipsum", true) : (title, false)
        case "@contents"?:
            (text.string, isSample) = (contentsTitle, false)
        case "@chapter"?:
            let sample = Self.chapterNames[(chapter - 1) % Self.chapterNames.count]
            (text.string, isSample) = (chapterName ?? sample, chapterName == nil)
        case "@number"?: text.string = "\(chapter)"
        case let string?: text.string = string
        case nil: if !isContents { text.string = sample(spec, role, design, frame, points: text.pointSizeFactor * page.height * 72) }
        }
        if design.isCaps == true { text.string = text.string.uppercased() }
        if role == .title || role == .heading { shrink(&text, to: frame, design: design, boxed: spec.boxed == true) }

        return TextSlot(id: ids.next(), frame: frame, text: text, isLocked: true,
                        isTopAligned: spec.boxed == true ? nil : true, isContents: isContents ? true : nil,
                        isTitle: role == .title && !isDisplay ? true : nil, isBoxed: spec.boxed,
                        role: isDisplay || role == .heading || role == .caption ? role : nil,
                        placeholder: isSample && !isContents ? text.string : nil)
    }

    /// Lorem ipsum that fills most of a box. Widths are estimated, on the safe
    /// side, since this package has no fonts.
    private func sample(_ spec: StarterTemplate.Layout.Text, _ role: TextRole, _ design: StarterTemplate.Style,
                        _ frame: NormRect, points: Double) -> String {
        let letters = frame.width * page.width * 72 / (points * 0.5 * (design.width ?? 1))
        let lines = (frame.height * page.height * 72 / (points * 1.45)).rounded(.down)
        var count = max(3, min(spec.words ?? .max, Int(letters * lines / 6.7 * 0.8)))
        // No last paragraph of only a few words.
        if count > Self.lorem.count, count % Self.lorem.count < 15 { count -= count % Self.lorem.count }
        if count > 5, Self.lorem[(count - 1) % Self.lorem.count].count < 4 { count -= 1 }
        var words = (0..<count).map { String(Self.lorem[$0 % Self.lorem.count]) }
        if let last = words.last { words[count - 1] = last.trimmingCharacters(in: .punctuationCharacters) + "." }
        if design.hasLeadIn == true, role == .body { for i in 0..<min(3, count) { words[i] = words[i].uppercased() } }
        // A new paragraph each time the text starts over.
        let paragraphs = stride(from: 0, to: count, by: Self.lorem.count).map {
            words[$0..<min(count, $0 + Self.lorem.count)].joined(separator: " ")
        }
        return (design.hasLeadIn == true ? spec.lead.map { $0 + " " } ?? "" : "") + paragraphs.joined(separator: "\n\n")
    }

    /// Sets a title smaller until its lines and its longest word fit the box.
    private func shrink(_ text: inout StyledText, to frame: NormRect, design: StarterTemplate.Style, boxed: Bool) {
        let padding = boxed ? 0.06 : 0      // the frame's, in shares of the page height
        let width = (frame.width - padding / page.aspectRatio) / (design.width ?? 1)
        let height = (frame.height - padding) / max(1, (design.line ?? 1) / 1.15)
        let longest = text.string.split(whereSeparator: \.isWhitespace)
            .map { Page.emWidth($0) * 0.95 + Double($0.count) * (text.tracking ?? 0) }.max() ?? 0
        let smallest = 8 / (page.height * 72)
        while text.pointSizeFactor > smallest,
              longest * text.pointSizeFactor / page.aspectRatio > width
                || Page.titleHeight(text, width: width, pageSize: page) > height {
            text.pointSizeFactor *= 0.95
        }
    }
}
