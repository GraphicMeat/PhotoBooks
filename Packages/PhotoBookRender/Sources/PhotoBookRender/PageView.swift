import CoreGraphics
import PhotoBookCore
import SwiftUI

// MARK: - Slot content (pure, synchronous)

/// What a photo slot currently shows. Pure data — both the async screen
/// path and the synchronous snapshot path (golden tests, Plan 6 previews)
/// reduce to this before drawing, so they cannot diverge.
enum PhotoSlotDisplayState: Equatable {
    /// Slot has no photo assigned (`photoID == nil`).
    case empty
    /// Thumbnail fetch is in flight.
    case loading
    /// Thumbnail decoded; drawn with `SlotGeometry.imageDrawRect`.
    case loaded(CGImage)
    /// `PhotoRef.isMissing`, the ID has no `PhotoRef`, or the fetch failed.
    case missing
}

/// What a finished slot load may do to the view's state.
///
/// Cancellation must NEVER latch a failure. Providers surface cooperative
/// cancellation as their own typed error (`PhotoProviderError.cancelled`),
/// not `CancellationError`, so type-matching alone misses it; the task's own
/// cancelled flag is the reliable signal. A cancelled load's result belongs
/// to a load key the view has already moved off, and writing it strands the
/// slot on the missing-photo placeholder until that key changes again —
/// which is why a freshly opened book showed placeholders until the user
/// switched pages.
enum SlotLoadOutcome: Equatable {
    /// Adopt the decoded image.
    case show
    /// Draw the missing-photo placeholder: the photo really did not load.
    case fail
    /// Drop the result on the floor.
    case ignore

    static func of(error: Error?, taskCancelled: Bool) -> SlotLoadOutcome {
        if taskCancelled { return .ignore }
        guard let error else { return .show }
        return error is CancellationError ? .ignore : .fail
    }
}

/// Draws one photo slot's content at a fixed size. No async, no state —
/// everything it renders is a pure function of its inputs.
struct PhotoSlotContent: View {
    let state: PhotoSlotDisplayState
    let crop: NormRect
    let size: CGSize
    let cornerRadius: Double
    let isHighlighted: Bool
    var isReplaceSource: Bool = false
    var hidesEmpty = false
    /// The side where the photo goes on over the fold; its outline stays open there.
    var foldEdge: HorizontalEdge?

    var body: some View {
        ZStack {
            switch state {
            case .empty where hidesEmpty:
                Color.clear
            case .empty, .loading:
                Color(white: 0.85)
            case .loaded(let image):
                let drawRect = SlotGeometry.imageDrawRect(
                    slotRect: CGRect(origin: .zero, size: size),
                    crop: crop,
                    pixelWidth: image.width,
                    pixelHeight: image.height
                )
                Color(white: 0.85)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: drawRect.width, height: drawRect.height)
                    .position(x: drawRect.midX, y: drawRect.midY)
            case .missing:
                // One accessibility element carrying a LABEL — VoiceOver
                // otherwise announces nothing for a slot whose photo is gone,
                // and it is the only hook a UI test can assert on: an
                // ancestor's `accessibilityIdentifier` (e.g. "cover-sheet")
                // propagates down and overwrites any identifier set here,
                // while the label survives.
                ZStack {
                    Color(white: 0.8)
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: max(12, min(size.width, size.height) * 0.25)))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(Text("Missing photo", bundle: .module))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay {
            if let foldEdge, isReplaceSource || isHighlighted {
                HalfOutline(foldEdge: foldEdge)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: isReplaceSource ? [6, 4] : []))
            } else if isReplaceSource {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [6, 4]))
            } else if isHighlighted {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Color.accentColor, lineWidth: 3)
            }
        }
        // Purely visual: the slot's interactivity lives in `SlotEditingModifier`
        // (`.contentShape(Rectangle())` + `.gesture`). The aspect-filled image is
        // drawn WIDER than the slot (`SlotGeometry.imageDrawRect`) and `.clipShape`
        // clips pixels, not hits — an opaque, gesture-less `Image` would otherwise
        // swallow clicks meant for whatever it overhangs (the neighbouring cover panel).
        .allowsHitTesting(false)
    }
}

/// Three sides of a rectangle, open at the fold: with the other half's outline
/// it goes once around the whole photo.
private struct HalfOutline: Shape {
    let foldEdge: HorizontalEdge

    func path(in rect: CGRect) -> Path {
        let fold = foldEdge == .leading ? rect.minX : rect.maxX
        let outer = foldEdge == .leading ? rect.maxX : rect.minX
        return Path {
            $0.addLines([CGPoint(x: fold, y: rect.minY), CGPoint(x: outer, y: rect.minY),
                         CGPoint(x: outer, y: rect.maxY), CGPoint(x: fold, y: rect.maxY)])
        }
    }
}

/// Draws one text slot's content at a fixed size, with the PDF's own code at
/// print size, scaled to the screen. Font metrics round differently at other
/// sizes, so this is what keeps lines breaking and spacing as they print.
struct TextSlotContent: View {
    let slot: TextSlot
    let book: Book
    let size: CGSize
    let renderHeight: Double

    private var text: StyledText { slot.text }
    private var isTopAligned: Bool { slot.isTopAligned == true }

    var body: some View {
        let _ = DownloadedFonts.shared.revision
        let printHeight = PresetLibrary.preset(id: book.presetID)
            .map { $0.trimSize.height * PDFExporter.pointsPerInch } ?? renderHeight
        let scale = renderHeight / printHeight
        // Top-aligned text has its capitals at the top of the box; taller
        // letters and accents reach over it, where a canvas would cut them.
        let above = isTopAligned ? text.pointSizeFactor * renderHeight : 0
        Canvas { context, _ in
            guard scale > 0 else { return }
            context.scaleBy(x: scale, y: scale)
            context.withCGContext { cgContext in
                PDFText.draw(slot, style: book.style,
                             slotRect: CGRect(x: 0, y: above / scale, width: size.width / scale, height: size.height / scale),
                             renderHeight: printHeight, in: cgContext)
            }
        }
        .frame(width: size.width, height: size.height + above)
        .padding(.top, -above)
        // A canvas says nothing to VoiceOver by itself.
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: text.string))
        .accessibilityAddTraits(.isStaticText)
        // Same contract as `PhotoSlotContent`: taps come from
        // `SlotEditingModifier`, and this view must not eat clicks belonging
        // to the view underneath.
        .allowsHitTesting(false)
    }

    /// Model alignment → horizontal frame alignment.
    static func frameAlignment(_ alignment: PhotoBookCore.TextAlignment) -> Alignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        case .justified: .leading
        }
    }
}

/// The page's printed number, drawn over a page of `renderSize`; nothing for
/// a page without one.
struct PageNumberView: View {
    let page: Page
    let book: Book
    let renderSize: CGSize

    var body: some View {
        if let slot = book.printedPageNumber(on: page) {
            let rect = SlotGeometry.rect(for: slot.frame, in: renderSize)
            TextSlotContent(slot: slot, book: book,
                            size: rect.size, renderHeight: Double(renderSize.height))
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }
}

extension Book {
    /// `pageNumberSlot` in a color that reads on the page's background.
    func printedPageNumber(on page: Page) -> TextSlot? {
        guard var slot = pageNumberSlot(for: page) else { return nil }
        // A footer in a color of its own keeps it, but on a page in another color it might vanish.
        if style.textStyles?[TextRole.footer.rawValue] != nil, style.footer != nil, page.backgroundColorHex == nil { return slot }
        slot.text.colorHex = PDFExporter.contrastingTextColorHex(
            forBackground: backgroundHex(of: page))
        return slot
    }
}

private extension TextSlot {
    /// The box without its text.
    var emptied: TextSlot {
        var slot = self
        slot.text.string = ""
        return slot
    }
}

// MARK: - Shared page chrome

/// Lays out one page at a fixed render size: background color, then photo
/// slots, then text slots — content for BOTH injected (async + editing
/// chrome on screen, preloaded plain content in snapshots). All coordinates
/// come from `SlotGeometry`.
struct PageLayoutView<SlotView: View, TextView: View>: View {
    let page: Page
    let style: BookStyle
    let background: String
    let renderSize: CGSize
    @ViewBuilder let photoSlotContent: (PhotoSlot, CGRect, Double) -> SlotView
    @ViewBuilder let textSlotContent: (TextSlot, CGRect) -> TextView

    var body: some View {
        let radius = SlotGeometry.cornerRadius(style: style, in: renderSize)
        ZStack(alignment: .topLeading) {
            Color(hex: background)
            ForEach(page.photoSlots) { slot in
                let rect = SlotGeometry.rect(for: slot.frame, in: renderSize)
                photoSlotContent(slot, rect, radius)
                    .position(x: rect.midX, y: rect.midY)
            }
            ForEach(page.textSlots) { slot in
                let rect = SlotGeometry.rect(for: slot.frame, in: renderSize)
                textSlotContent(slot, rect)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: renderSize.width, height: renderSize.height)
    }
}

// MARK: - Async slot loading (screen path)

/// Loads and shows one photo slot's thumbnail. The load task is keyed on
/// photo ID + bucketed pixel size, so scrolling and window resizes reuse
/// in-flight work and the view never reloads for sub-bucket size changes.
struct AsyncPhotoSlotView: View {
    let slot: PhotoSlot
    let ref: PhotoRef?
    let imageStore: any ImageStore
    let size: CGSize
    let cornerRadius: Double
    let isHighlighted: Bool
    var isReplaceSource: Bool = false
    var hidesEmpty = false
    var foldEdge: HorizontalEdge?

    @State private var loadedImage: CGImage?
    @State private var loadFailed = false

    private struct LoadKey: Equatable {
        var photoID: PhotoID?
        var pixelSize: Int
    }

    /// The state to draw. When no image has loaded yet, fall back to a
    /// synchronous cache peek so a reflow (new slot IDs, fresh `@State`) paints
    /// the already-cached thumbnail on first frame instead of a gray placeholder.
    private func displayState(pixelSize: Int) -> PhotoSlotDisplayState {
        guard let photoID = slot.photoID else { return .empty }
        guard let ref, !ref.isMissing, !loadFailed else { return .missing }
        let shownImage = loadedImage
            ?? imageStore.cachedThumbnail(for: photoID, maxPixelSize: pixelSize)
        if let shownImage { return .loaded(shownImage) }
        return .loading
    }

    var body: some View {
        let pixelSize = SlotGeometry.thumbnailPixelSize(for: size)
        PhotoSlotContent(state: displayState(pixelSize: pixelSize), crop: slot.crop, size: size,
                         cornerRadius: cornerRadius, isHighlighted: isHighlighted,
                         isReplaceSource: isReplaceSource, hidesEmpty: hidesEmpty, foldEdge: foldEdge)
            .task(id: LoadKey(photoID: slot.photoID, pixelSize: pixelSize)) {
                loadedImage = nil
                loadFailed = false
                guard let photoID = slot.photoID, let ref, !ref.isMissing else { return }
                var image: CGImage?
                var failure: Error?
                do {
                    image = try await imageStore.thumbnail(for: photoID, maxPixelSize: pixelSize)
                } catch {
                    failure = error
                }
                switch SlotLoadOutcome.of(error: failure, taskCancelled: Task.isCancelled) {
                case .show: loadedImage = image
                case .fail: loadFailed = true
                case .ignore: break   // view went away or the key moved on
                }
            }
    }
}

// MARK: - Editing chrome (Plan 5, additive)

/// Per-slot editing chrome: lock badge, selection ring for text slots,
/// tap/double-tap routing, and the per-slot accessibility identifier.
/// With `nil` interactions it passes content through UNTOUCHED — browsing
/// behavior (and the golden images) stay byte-identical to Plan 4.
struct SlotEditingModifier: ViewModifier {
    enum Kind: String {
        case photo, text
    }

    let slotID: UUID
    let kind: Kind
    let index: Int
    /// Namespaces the accessibility identifier. The cover sheet draws two
    /// pages side by side, so back-cover slots must not collide with the
    /// front cover's page-local `slot-photo-0`.
    var identifierPrefix: String = ""
    let isLocked: Bool
    let isHighlighted: Bool
    let interactions: PageEditingInteractions?

    func body(content: Content) -> some View {
        if let interactions {
            content
                .overlay {
                    if kind == .text && isHighlighted {
                        Rectangle().stroke(Color.accentColor, lineWidth: 2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(4)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .gesture(ExclusiveGesture(
                    TapGesture(count: 2).onEnded {
                        switch kind {
                        case .photo: interactions.onDoubleTapPhotoSlot(slotID)
                        case .text: interactions.onDoubleTapTextSlot(slotID)
                        }
                    },
                    TapGesture().onEnded {
                        switch kind {
                        case .photo: interactions.onTapPhotoSlot(slotID)
                        case .text: interactions.onTapTextSlot(slotID)
                        }
                    }
                ))
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("\(identifierPrefix)slot-\(kind.rawValue)-\(index)")
        } else {
            content
        }
    }
}

// MARK: - Public views (contract)

/// Renders one book page at its preset's aspect ratio, sized by its
/// container. Photo slots load thumbnails asynchronously through the
/// injected `ImageStore`; `highlightedSlotID` draws an accent border
/// (photo slots) or ring (text slots, editing mode only).
public struct PageView: View {
    let page: Page
    let book: Book
    let preset: PrintPreset
    let imageStore: any ImageStore
    let highlightedSlotID: UUID?
    let replaceSourceSlotID: UUID?
    var interactions: PageEditingInteractions?

    /// Live move/resize preview for the highlighted photo slot (nil when idle).
    @State private var previewFrame: (slotID: UUID, frame: NormRect)?

    public init(page: Page, book: Book, preset: PrintPreset, imageStore: any ImageStore,
                highlightedSlotID: UUID?, replaceSourceSlotID: UUID? = nil) {
        self.page = page
        self.book = book
        self.preset = preset
        self.imageStore = imageStore
        self.highlightedSlotID = highlightedSlotID
        self.replaceSourceSlotID = replaceSourceSlotID
    }

    /// Editing chrome (additive, Plan 5): slot tap/double-tap callbacks, lock
    /// badges, selection ring on text slots, and per-slot accessibility
    /// identifiers (`slot-photo-<index>` / `slot-text-<index>`, page-local
    /// indices). `nil` (the default) renders exactly the Plan 4 browsing
    /// behavior — pixel-tested.
    public func editing(_ interactions: PageEditingInteractions?) -> PageView {
        var copy = self
        copy.interactions = interactions
        return copy
    }

    /// `backcover-` for the back cover, "" elsewhere — see `identifierPrefix`.
    private var slotIdentifierPrefix: String {
        page.role == .backCover ? "backcover-" : ""
    }

    public var body: some View {
        let refByID = Dictionary(book.photoLibrary.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        // Both halves of a photo across the fold.
        let highlighted = highlightedSlotID.map(book.photoSlotIDs(with:)) ?? []
        let replaced = replaceSourceSlotID.map(book.photoSlotIDs(with:)) ?? []
        GeometryReader { proxy in
            PageLayoutView(page: page, style: book.style, background: book.backgroundHex(of: page), renderSize: proxy.size) { slot, rect, radius in
                let effectiveFrame = (previewFrame?.slotID == slot.id) ? previewFrame!.frame : slot.frame
                let effectiveRect = SlotGeometry.rect(for: effectiveFrame, in: proxy.size)
                AsyncPhotoSlotView(
                    slot: slot,
                    ref: slot.photoID.flatMap { refByID[$0] },
                    imageStore: imageStore,
                    size: effectiveRect.size,
                    cornerRadius: radius,
                    isHighlighted: highlighted.contains(slot.id),
                    isReplaceSource: replaced.contains(slot.id),
                    hidesEmpty: book.hidesEmptySlots(of: page),
                    foldEdge: [highlighted, replaced].contains { $0.count == 2 && $0.contains(slot.id) }
                        ? (page.half == .left ? .trailing : .leading) : nil
                )
                .overlay {
                    // Screen only: says that the gray box waits for a photo.
                    if interactions != nil, slot.photoID == nil, !book.hidesEmptySlots(of: page) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: max(10, min(36, min(effectiveRect.width, effectiveRect.height) * 0.3))))
                            .foregroundStyle(.gray)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .modifier(SlotEditingModifier(
                    slotID: slot.id, kind: .photo,
                    index: page.photoSlots.firstIndex(where: { $0.id == slot.id }) ?? 0,
                    identifierPrefix: slotIdentifierPrefix,
                    // An empty place shows its photo symbol; the lock there says nothing.
                    isLocked: slot.isLocked && slot.photoID != nil,
                    isHighlighted: slot.id == highlightedSlotID,
                    interactions: interactions))
                .anchorPreference(key: SelectedSlotBoundsKey.self, value: .bounds) {
                    slot.id == highlightedSlotID ? $0 : nil
                }
                .offset(x: effectiveRect.midX - rect.midX, y: effectiveRect.midY - rect.midY)
            } textSlotContent: { slot, rect in
                let effectiveFrame = (previewFrame?.slotID == slot.id) ? previewFrame!.frame : slot.frame
                let effectiveRect = SlotGeometry.rect(for: effectiveFrame, in: proxy.size)
                if let textEditor = interactions?.textEditor, interactions?.typingSlotID == slot.id {
                    // Its frame, if any, with the text view on top.
                    TextSlotContent(slot: slot.emptied, book: book, size: rect.size, renderHeight: Double(proxy.size.height))
                        .accessibilityHidden(true)
                        // Outside the box, whose top edge touches the capitals.
                        .overlay { Rectangle().stroke(Color.accentColor, lineWidth: 1).padding(-4).allowsHitTesting(false) }
                        .overlay(alignment: .topLeading) { textEditor(slot, rect.size, Double(proxy.size.height)) }
                } else {
                TextSlotContent(slot: slot,
                                book: book,
                                size: effectiveRect.size,
                                renderHeight: Double(proxy.size.height))
                    .overlay {
                        // Screen only: an empty box of a text layout would be invisible.
                        if interactions != nil, page.hasTextLayout, slot.text.string.isEmpty {
                            Rectangle()
                                .stroke(.gray, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .overlay { Text("Your text", bundle: .module).foregroundStyle(.gray) }
                                .allowsHitTesting(false)
                        }
                    }
                    .modifier(SlotEditingModifier(
                        slotID: slot.id, kind: .text,
                        index: page.textSlots.firstIndex(where: { $0.id == slot.id }) ?? 0,
                        identifierPrefix: slotIdentifierPrefix,
                        isLocked: slot.isUserLocked == true,
                        isHighlighted: slot.id == highlightedSlotID,
                        interactions: interactions))
                    // The modifier makes a new element, which drops the text's own label.
                    .accessibilityLabel(Text(verbatim: slot.text.string))
                    .anchorPreference(key: SelectedSlotBoundsKey.self, value: .bounds) {
                        slot.id == highlightedSlotID ? $0 : nil
                    }
                    .offset(x: effectiveRect.midX - rect.midX, y: effectiveRect.midY - rect.midY)
                }
            }
            .overlay { PageNumberView(page: page, book: book, renderSize: proxy.size) }
            .overlay {
                // Moving one half alone would tear a photo across the fold.
                if let interactions, highlighted.count == 1,
                   let slot = page.photoSlots.first(where: { $0.id == highlightedSlotID }) {
                    let live = (previewFrame?.slotID == slot.id) ? previewFrame!.frame : slot.frame
                    let aspect = preset.trimSize.aspectRatio      // width / height
                    let margin = book.style.pageMargin
                    // pageMargin is a fraction of the min page dimension;
                    // convert to a normalized inset per axis.
                    let insetX = margin * min(1.0, 1.0 / aspect)
                    let insetY = margin * min(1.0, aspect)
                    SlotManipulationHandles(
                        slotID: slot.id,
                        frame: live,
                        renderSize: proxy.size,
                        pageInsetX: insetX,
                        pageInsetY: insetY,
                        neighbors: page.photoSlots.filter { $0.id != slot.id }.map(\.frame),
                        onPreview: { newFrame in
                            if let newFrame { previewFrame = (slot.id, newFrame) }
                            else { previewFrame = nil }
                        },
                        onCommit: { finalFrame in
                            previewFrame = nil
                            interactions.onSetPhotoSlotFrame(slot.id, finalFrame)
                        },
                        onTap: { interactions.onTapPhotoSlot(slot.id) },
                        onDoubleTap: { interactions.onDoubleTapPhotoSlot(slot.id) }
                    )
                }
            }
            .overlay {
                if let interactions, interactions.typingSlotID == nil,
                   let slot = page.textSlots.first(where: { $0.id == highlightedSlotID }) {
                    let live = (previewFrame?.slotID == slot.id) ? previewFrame!.frame : slot.frame
                    let aspect = preset.trimSize.aspectRatio      // width / height
                    let margin = book.style.pageMargin
                    // pageMargin is a fraction of the min page dimension;
                    // convert to a normalized inset per axis.
                    let insetX = margin * min(1.0, 1.0 / aspect)
                    let insetY = margin * min(1.0, aspect)
                    let neighbors = page.photoSlots.map(\.frame)
                        + page.textSlots.filter { $0.id != slot.id }.map(\.frame)
                    TextSlotManipulationHandles(
                        slotID: slot.id,
                        frame: live,
                        renderSize: proxy.size,
                        pageInsetX: insetX,
                        pageInsetY: insetY,
                        neighbors: neighbors,
                        isLocked: slot.isUserLocked == true,
                        onPreview: { newFrame in
                            if let newFrame { previewFrame = (slot.id, newFrame) }
                            else { previewFrame = nil }
                        },
                        onCommit: { finalFrame in
                            previewFrame = nil
                            interactions.onSetTextSlotFrame(slot.id, finalFrame)
                        },
                        onTap: { interactions.onTapTextSlot(slot.id) },
                        onDoubleTap: { interactions.onDoubleTapTextSlot(slot.id) }
                    )
                }
            }
        }
        .aspectRatio(preset.trimSize.aspectRatio, contentMode: .fit)
    }
}

/// Two facing pages with a spine gap. `nil` page = blank (page-colored)
/// placeholder, so single-page spreads (cover, odd tail) keep their shape.
public struct SpreadView: View {
    let leftPage: Page?
    let rightPage: Page?
    let book: Book
    let preset: PrintPreset
    let imageStore: any ImageStore

    /// Spine gap between facing pages, in points.
    static let spineGap: CGFloat = 8

    public init(leftPage: Page?, rightPage: Page?, book: Book, preset: PrintPreset,
                imageStore: any ImageStore) {
        self.leftPage = leftPage
        self.rightPage = rightPage
        self.book = book
        self.preset = preset
        self.imageStore = imageStore
    }

    public var body: some View {
        HStack(spacing: Self.spineGap) {
            pageOrBlank(leftPage)
            pageOrBlank(rightPage)
        }
    }

    @ViewBuilder
    private func pageOrBlank(_ page: Page?) -> some View {
        if let page {
            PageView(page: page, book: book, preset: preset, imageStore: imageStore,
                     highlightedSlotID: nil)
        } else {
            Color(hex: book.style.backgroundColorHex)
                .opacity(0.5)
                .aspectRatio(preset.trimSize.aspectRatio, contentMode: .fit)
        }
    }
}

// MARK: - Synchronous snapshot (golden tests, Plan 6 previews)

/// Renders a page synchronously from preloaded images — no tasks, no state.
/// `ImageRenderer` cannot pump `.task` modifiers, so golden tests prefetch
/// thumbnails from an `ImageStore` and hand them in here. Uses the same
/// `PageLayoutView`/`PhotoSlotContent`/`SlotGeometry` as `PageView`, so a
/// golden match here pins the screen renderer's layout math too. Editing
/// chrome never appears here — snapshots are print-truth.
struct PageSnapshotView: View {
    let page: Page
    let book: Book
    let renderSize: CGSize
    let images: [PhotoID: CGImage]

    var body: some View {
        PageLayoutView(page: page, style: book.style, background: book.backgroundHex(of: page), renderSize: renderSize) { slot, rect, radius in
            PhotoSlotContent(state: displayState(for: slot), crop: slot.crop, size: rect.size,
                             cornerRadius: radius, isHighlighted: false, hidesEmpty: book.hidesEmptySlots(of: page))
        } textSlotContent: { slot, rect in
            TextSlotContent(slot: slot,
                            book: book,
                            size: rect.size,
                            renderHeight: Double(renderSize.height))
        }
        .overlay { PageNumberView(page: page, book: book, renderSize: renderSize) }
    }

    private func displayState(for slot: PhotoSlot) -> PhotoSlotDisplayState {
        guard let photoID = slot.photoID else { return .empty }
        let ref = book.photoLibrary.first { $0.id == photoID }
        guard let ref, !ref.isMissing else { return .missing }
        guard let image = images[photoID] else { return .missing }
        return .loaded(image)
    }
}
