import AppSupport
import EditCore
import Foundation
import Observation
import PhotoBookCore
import PhotoBookImport
import PhotoBookRender

/// What the crop editor needs to open on a slot: the stored crop plus both
/// TRUE aspects (slot aspect corrected by page size — D6). Derived by the
/// model, consumed by `CropEditorView` (Task 7).
public struct CropEditorContext: Identifiable, Equatable {
    public var slotID: UUID
    public var photoID: PhotoID
    public var baseCrop: NormRect
    public var photoAspect: Double
    public var slotAspect: Double
    public var id: UUID { slotID }

    public init(slotID: UUID, photoID: PhotoID, baseCrop: NormRect,
                photoAspect: Double, slotAspect: Double) {
        self.slotID = slotID
        self.photoID = photoID
        self.baseCrop = baseCrop
        self.photoAspect = photoAspect
        self.slotAspect = slotAspect
    }
}

/// What the editor sheet of the spine title needs to open. The spine is a
/// `StyledText` like any caption, it just keeps its string in `Book.title`.
public struct SpineEditorContext: Identifiable, Equatable {
    public var text: StyledText
    public let id = UUID()
}

/// Text views put their own steps, letter by letter, into the undo manager they
/// find, even when told not to undo. Only the model's steps count, and those
/// come with a handler.
private final class TypingUndoManager: UndoManager, @unchecked Sendable {
    /// Takes what is recorded and never gives it back.
    private let ignored = UndoManager()

    override init() {
        super.init()
        groupsByEvent = false
    }

    override func registerUndo(withTarget target: Any, selector: Selector, object: Any?) {}
    override func prepare(withInvocationTarget target: Any) -> Any {
        ignored.removeAllActions()
        return ignored.prepare(withInvocationTarget: target)
    }
}

/// A text box while the user types in it. The book gets the text when typing
/// pauses or ends, so all of a burst is one step to undo.
@MainActor public struct Typing {
    public let slotID: UUID
    public internal(set) var text: StyledText
    /// What is selected, in UTF-16 units; empty = the cursor.
    public internal(set) var selection: Range<Int>
    /// The look the next letter gets, chosen with nothing selected.
    var pending: TextFormat?
    /// The text when typing began, and as the book has it now.
    let original: StyledText
    var saved: StyledText
    /// Undo while typing goes back burst by burst; the book's own takes over after.
    public let undo: UndoManager = TypingUndoManager()
    /// Where the burst that is one step to undo goes on; nil = the next edit starts one.
    var burstEnd: Int?
}

/// The single mediator between editing views and the document/engine (D1):
/// wraps `BookDocument` + `BookEngine` + the current `PrintPreset`. Views
/// never call `document.mutate` or the engine directly — every edit is a
/// model method, and every model method is one `apply` call, so undo is
/// uniform by construction. Selection lives here (never undoable).
@Observable @MainActor
public final class BookEditorModel {

    @ObservationIgnored let document: BookDocument
    /// Engine operations (reshuffle/alternatives/placeRemaining) arrive in
    /// Task 5; the instance lives here so they slot in without churn.
    @ObservationIgnored private let engine = BookEngine()
    /// Used by the missing-photo sweep (Task 8) to probe PhotoKit assets.
    @ObservationIgnored private let photoKitProvider: PhotoKitProvider

    /// Supplied by the browser from the SwiftUI environment; every mutation
    /// registers its inverse against it.
    @ObservationIgnored public weak var undoManager: UndoManager?

    // MARK: Selection (model state, never undoable — D1)

    public private(set) var selectedPageID: UUID?
    public private(set) var selectedSlotID: UUID?
    public private(set) var selectedTextSlotID: UUID?

    /// When non-nil, the next photo-slot tap (or tray assignment) replaces the
    /// photo in this slot instead of moving selection. Entered via the popover
    /// Replace button; drives the snackbar. Model state, never undoable.
    public private(set) var replaceSourceSlotID: UUID?

    public var isReplacing: Bool { replaceSourceSlotID != nil }

    // MARK: Sheet routing

    public var cropEditingContext: CropEditorContext?
    public var spineEditingContext: SpineEditorContext?
    public private(set) var typing: Typing?
    @ObservationIgnored private var typingPause: Task<Void, Never>?

    /// Pre-scored "try next layout" candidates for the selected page (the
    /// template strip's data). Refreshed on selection change and after
    /// every mutation — the engine derives them from the page's own UUID,
    /// so they are stable across calls (Plan 2).
    private(set) var alternativeCandidates: [LayoutCandidate] = []

    /// Layout choices for the selected page grouped by photo count (9 → 1),
    /// the count-grouped strip's data. Refreshed with `alternativeCandidates`.
    public private(set) var layoutOptionsByCount: [(count: Int, candidates: [LayoutCandidate])] = []

    /// Layouts that put a block of text on the selected page, the strip's
    /// "With text" group. Refreshed alongside `layoutOptionsByCount`.
    public private(set) var textLayoutOptions: [LayoutCandidate] = []

    /// Spread templates offered for the selected page's spread (empty unless
    /// the selection is a spread member) — the spread-template strip's data.
    /// Refreshed alongside `layoutOptionsByCount`.
    public private(set) var spreadTemplateOptions: [SpreadTemplateProvider.Template] = []

    // MARK: Review flags (preset switch)

    /// Review flags for pages a cross-class preset switch could NOT
    /// relayout (the cover + lock-frozen pages). Ephemeral UI state, NOT
    /// persisted: the spec's "review flag" is a UX affordance ("look at
    /// this page"), not book content — the model schema is unchanged and
    /// saved documents stay byte-stable. Keyed to the presetID it was
    /// computed under, so undo (which restores the old presetID through
    /// the document snapshot) empties the set with no undo-stack hook —
    /// and redo brings it back.
    private var reviewSet: Set<UUID> = []
    private var reviewPresetID: String?

    public var pagesNeedingReview: Set<UUID> {
        reviewPresetID == document.book.presetID ? reviewSet : []
    }

    public init(document: BookDocument, photoKitProvider: PhotoKitProvider = PhotoKitProvider(),
                preflightDebounce: Duration = .milliseconds(500)) {
        self.document = document
        self.photoKitProvider = photoKitProvider
        self.preflightDebouncer = Debouncer(interval: preflightDebounce)
    }

    // MARK: Derived state

    public var book: Book { document.book }

    public var preset: PrintPreset {
        PresetLibrary.preset(id: document.book.presetID) ?? PresetLibrary.all()[0]
    }

    var pageSize: SizeInches { preset.trimSize }

    public var unplacedPhotoIDs: [PhotoID] { EditMutations.unplacedPhotoIDs(in: document.book) }

    public var unplacedPhotos: [PhotoRef] {
        let ids = Set(unplacedPhotoIDs)
        return document.book.photoLibrary.filter { ids.contains($0.id) }
    }

    /// True when every library photo is filesystem-sourced (folder import), so
    /// "Add from Library" should open a file importer instead of the Photos
    /// picker. Derived from the refs already in the book — no source flag on
    /// the book itself. Empty or mixed → false (offer the Photos picker).
    public var isFolderSourced: Bool {
        let library = document.book.photoLibrary
        return !library.isEmpty && library.allSatisfy {
            if case .file = $0.source { return true } else { return false }
        }
    }

    /// The photo slot with this ID wherever it lives — an interior page or the
    /// back cover, which sits outside `book.pages[]` (issue #5).
    private func photoSlot(_ slotID: UUID?) -> PhotoSlot? {
        guard let slotID,
              let location = EditMutations.locatePhotoSlot(slotID, in: document.book),
              let page = document.book.page(at: location.page) else { return nil }
        return page.photoSlots[location.slotIndex]
    }

    /// Mirror of `photoSlot(_:)` for text boxes.
    private func textSlot(_ slotID: UUID?) -> TextSlot? {
        guard let slotID,
              let location = EditMutations.locateTextSlot(slotID, in: document.book),
              let page = document.book.page(at: location.page) else { return nil }
        return page.textSlots[location.slotIndex]
    }

    /// True when the selected photo sits on the back cover — a surface the
    /// engine never lays out, so weight/layout actions do not apply to it.
    public var selectedSlotIsOnBackCover: Bool {
        guard let slotID = selectedSlotID else { return false }
        return EditMutations.locatePhotoSlot(slotID, in: document.book)?.page == .backCover
    }

    public var selectedSlotHasPhoto: Bool {
        photoSlot(selectedSlotID)?.photoID != nil
    }

    public var selectedPageIsLocked: Bool {
        guard let pageID = selectedPageID else { return false }
        return document.book.pages.first(where: { $0.id == pageID })?.isLocked ?? false
    }

    /// Effective edge style for the selected page:
    /// page override if set, otherwise the book-level default.
    public var selectedPageEdgeStyle: EdgeStyle {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }) else { return .framed }
        return page.edgeStyleOverride ?? document.book.style.edgeStyle
    }

    /// True when a standard (interior) page is selected — freeform text is
    /// interior-only; the cover keeps its own title system.
    public var canAddTextToSelectedPage: Bool {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }) else { return false }
        return page.role == .standard
    }

    // MARK: Selection

    public func selectPage(_ pageID: UUID?) {
        if pageID != selectedPageID { endTextEditing() }
        cancelReplace()
        selectedPageID = pageID
        // A text on another page isn't selected any more. A photo is: it can
        // be swapped with one there.
        if let id = selectedTextSlotID, textSlotPageID(id) != pageID { selectedTextSlotID = nil }
        // Opening a page acknowledges its review flag (the flag is a
        // prompt to look at the page, cleared once the user does).
        if let pageID { reviewSet.remove(pageID) }
        refreshAlternatives()
    }

    /// The editor opens on the first page (the cover). Previously the compact
    /// page list selected whichever row appeared first, so the opening page
    /// depended on the display (folded or unfolded iPhone Duo).
    public func selectFirstPageIfNeeded() {
        guard selectedPageID == nil, let first = document.book.pages.first else { return }
        selectPage(first.id)
    }

    /// Opens the exact placement reported by export, including the back cover.
    public func revealPreflightIssue(_ issue: PreflightIssue) {
        let book = document.book
        let page = issue.pageID.flatMap { id in
            book.pages.first { $0.id == id } ?? (book.backCover?.id == id ? book.backCover : nil)
        } ?? issue.pageIndex.flatMap { book.pages.indices.contains($0) ? book.pages[$0] : nil }
        guard let page else {
            deselectSlots()
            selectPage(book.pages.last?.id)
            return
        }
        deselectSlots()
        selectPage(page.id == book.backCover?.id ? book.pages.first?.id : page.id)
        switch issue.kind {
        case .missingPhoto(let photoID), .lowResolution(let photoID, _):
            selectedSlotID = page.photoSlots.first { $0.id == issue.slotID }?.id
                ?? page.photoSlots.first { $0.photoID == photoID }?.id
        case .textOverflow, .sampleText:
            selectedTextSlotID = page.textSlots.first { $0.id == issue.slotID }?.id
        case .pageCountOutOfRange:
            break
        }
    }

    /// Selection state machine. Default: tap selects; same slot deselects;
    /// a different slot MOVES selection (no implicit swap). In replace mode the
    /// next tap swaps the source slot's photo with the tapped slot, then exits.
    public func tapPhotoSlot(_ slotID: UUID) {
        endTextEditing()
        selectedTextSlotID = nil
        if let source = replaceSourceSlotID {
            replaceSourceSlotID = nil
            if source != slotID {
                let pageSize = pageSize
                apply { EditMutations.swapPhotos(in: &$0, slotA: source, slotB: slotID, pageSize: pageSize) }
            }
            selectedSlotID = nil
            return
        }
        if let selected = selectedSlotID, document.book.photoSlotIDs(with: selected).contains(slotID) {
            selectedSlotID = nil
        } else {
            selectedSlotID = slotID
            // Selecting a photo also selects its page, so per-page actions
            // (density, background, reset) target the page it lives on. The
            // back cover's page id is not in `pages[]`, which is exactly what
            // makes every interior-page action report "unavailable" for it.
            let pageID = photoSlotPageID(slotID)
            if pageID != selectedPageID {
                selectedPageID = pageID
                refreshAlternatives()
            }
        }
    }

    private func textSlotPageID(_ slotID: UUID) -> UUID? {
        EditMutations.locateTextSlot(slotID, in: document.book).flatMap { document.book.page(at: $0.page)?.id }
    }

    /// Id of the page a photo slot lives on (interior page or back cover).
    private func photoSlotPageID(_ slotID: UUID) -> UUID? {
        guard let loc = EditMutations.locatePhotoSlot(slotID, in: document.book) else { return nil }
        return document.book.page(at: loc.page)?.id
    }

    /// After a reflow mints new slot IDs, re-point selection to the slot now
    /// holding `photoID` (and its page). Clears slot selection if the photo is
    /// no longer placed. The selected page wins so the view doesn't move, and
    /// the cover comes last because it duplicates the lead photo.
    private func reselectPhoto(_ photoID: PhotoID?) {
        guard let photoID else { return }
        let pages = document.book.pages
        for page in pages.filter({ $0.id == selectedPageID })
            + pages.filter({ $0.role != .cover }) + pages.filter({ $0.role == .cover }) {
            if let slot = page.photoSlots.first(where: { $0.photoID == photoID }) {
                selectedSlotID = slot.id
                selectedPageID = page.id
                return
            }
        }
        selectedSlotID = nil
    }

    /// Also works on an empty frame, where the next pick fills it.
    public func beginReplaceSelectedPhoto() {
        guard selectedSlotID != nil else { return }
        replaceSourceSlotID = selectedSlotID
    }

    public func cancelReplace() {
        replaceSourceSlotID = nil
    }

    public func tapTextSlot(_ slotID: UUID) {
        endTextEditing()
        cancelReplace()
        selectedSlotID = nil
        selectedTextSlotID = selectedTextSlotID == slotID ? nil : slotID
        // The page comes along, as for a photo.
        if selectedTextSlotID != nil, let pageID = textSlotPageID(slotID), pageID != selectedPageID {
            selectedPageID = pageID
            refreshAlternatives()
        }
    }

    public func deselectSlots() {
        endTextEditing()
        cancelReplace()
        selectedSlotID = nil
        selectedTextSlotID = nil
    }

    // MARK: Tray

    public func assignFromTray(_ photoID: PhotoID) {
        let slotID = replaceSourceSlotID ?? selectedSlotID
        replaceSourceSlotID = nil
        guard let slotID else { return }
        let pageSize = pageSize
        let preset = preset
        let isFirst = photoSlot(slotID)?.photoID == nil
        apply {
            EditMutations.assignPhoto(in: &$0, photoID: photoID, toSlot: slotID, pageSize: pageSize)
            if isFirst { EditMutations.layOutPhotoPlace(in: &$0, slotID: slotID, engine: self.engine, preset: preset) }
        }
        // A new layout has new places: stay on the photo.
        if photoSlot(slotID) == nil { reselectPhoto(photoID) }
    }

    public func removeSelectedPhoto() {
        cancelReplace()
        guard let slotID = selectedSlotID else { return }
        let preset = preset
        apply { EditMutations.removePhotoClosingGap(in: &$0, fromSlot: slotID,
                                                    engine: self.engine, preset: preset) }
        if photoSlot(slotID) == nil { selectedSlotID = nil }
    }

    // MARK: Add photos to the library mid-edit (Replace dead-end fix)

    /// Appends `refs` not already in the library (dedupe by PhotoID). When
    /// Replace mode is armed and exactly one new photo arrives, swaps it into
    /// the target slot in the same undoable step (the `assignFromTray` path).
    /// Returns the IDs actually appended.
    @discardableResult
    public func addLibraryPhotos(_ refs: [PhotoRef]) -> [PhotoID] {
        let existing = Set(document.book.photoLibrary.map(\.id))
        let fresh = refs.filter { !existing.contains($0.id) }
        guard !fresh.isEmpty else { return [] }
        let replaceSlot = replaceSourceSlotID
        let assignID: PhotoID? = (replaceSlot != nil && fresh.count == 1) ? fresh[0].id : nil
        if assignID != nil { replaceSourceSlotID = nil }
        let pageSize = pageSize
        apply { book in
            book.photoLibrary.append(contentsOf: fresh)
            if let slotID = replaceSlot, let photoID = assignID {
                EditMutations.assignPhoto(in: &book, photoID: photoID, toSlot: slotID, pageSize: pageSize)
            }
        }
        return fresh.map(\.id)
    }

    /// Photos-library path: maps picker identifiers to refs off the concrete
    /// PhotoKit provider (mirrors the setup flow's `photoRefs(forIdentifiers:)`
    /// use) and appends them.
    public func addLibraryPhotos(fromIdentifiers identifiers: [String]) async {
        guard !identifiers.isEmpty,
              let refs = try? await photoKitProvider.photoRefs(forIdentifiers: identifiers)
        else { return }
        addLibraryPhotos(refs)
    }

    /// Folder path: builds file-sourced refs for user-picked image files (the
    /// same bookmark + metadata pipeline as relink) and appends them.
    public func addLibraryPhotos(fromFileURLs urls: [URL]) {
        var refs: [PhotoRef] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let bookmark = MissingPhotoSweep.makeBookmark(for: url),
                  let ref = try? MetadataReader.photoRef(forFileAt: url, bookmark: bookmark)
            else { continue }
            refs.append(ref)
        }
        addLibraryPhotos(refs)
    }

    // MARK: Crop

    public func beginCropEditing(_ slotID: UUID) {
        selectedTextSlotID = nil
        selectedSlotID = slotID
        selectedPageID = photoSlotPageID(slotID)
        cropEditingContext = cropEditorContext(forSlot: slotID)
    }

    public func beginCropEditingSelectedPhoto() {
        guard let selectedSlotID else { return }
        beginCropEditing(selectedSlotID)
    }

    func cropEditorContext(forSlot slotID: UUID) -> CropEditorContext? {
        guard let slot = photoSlot(slotID) else { return nil }
        guard let photoID = slot.photoID,
              let ref = document.book.photoLibrary.first(where: { $0.id == photoID }),
              !ref.isMissing
        else { return nil }
        // A photo across the fold is cropped whole, over both pages.
        if let place = document.book.spreadPhoto(ofSlot: slotID), place.pageSlotIDs.count == 2 {
            let whole = document.book.spreads[place.spread].photoSlots[place.slot]
            return CropEditorContext(
                slotID: slotID, photoID: photoID, baseCrop: whole.crop,
                photoAspect: ref.aspectRatio,
                slotAspect: 2 * trueSlotAspect(of: whole.frame, pageSize: pageSize))
        }
        return CropEditorContext(
            slotID: slotID, photoID: photoID, baseCrop: slot.crop,
            photoAspect: ref.aspectRatio,
            slotAspect: trueSlotAspect(of: slot.frame, pageSize: pageSize))
    }

    public func commitCrop(slotID: UUID, crop: NormRect) {
        apply { EditMutations.setCrop(in: &$0, slotID: slotID, crop: crop) }
    }

    // MARK: Text

    /// Starts typing in a text box. The contents list writes itself.
    public func beginTextEditing(_ slotID: UUID) {
        guard typing?.slotID != slotID else { return }
        endTextEditing()
        guard let slot = textSlot(slotID), slot.isUserLocked != true else { return }
        if selectedTextSlotID != slotID { tapTextSlot(slotID) }
        guard slot.isContents != true else { return }
        let end = slot.text.string.utf16.count
        // The first letter typed takes the place of all sample text.
        typing = Typing(slotID: slotID, text: slot.text, selection: slot.isPlaceholder ? 0..<end : end..<end,
                        original: slot.text, saved: slot.text)
    }

    /// `new` was typed, pasted or deleted in place of `range`.
    public func insertText(_ new: String, in range: Range<Int>) {
        guard let typing else { return }
        let goesOn = typing.burstEnd.map { range.isEmpty ? $0 == range.lowerBound : new.isEmpty && $0 == range.upperBound } ?? false
        if !goesOn { addTypingStep(back: typing.text, typing.selection) }
        self.typing!.text.replace(range, with: new)
        let written = range.lowerBound..<(range.lowerBound + new.utf16.count)
        if let pending = typing.pending, !new.isEmpty {
            self.typing!.text.change(from: self.typing!.text.format(at: written.lowerBound), to: pending, in: written)
        }
        self.typing!.pending = nil
        self.typing!.selection = written.upperBound..<written.upperBound
        self.typing!.burstEnd = written.upperBound
        saveTypingSoon()
    }

    /// The next Undo while typing brings back `text`, and Redo what is there now.
    private func addTypingStep(back text: StyledText, _ selection: Range<Int>) {
        guard let typing else { return }
        let opensGroup = !typing.undo.isUndoing && !typing.undo.isRedoing
        if opensGroup { typing.undo.beginUndoGrouping() }
        typing.undo.registerUndo(withTarget: self) { model in
            // `UndoManager` calls back where Undo was asked for: on the main actor.
            MainActor.assumeIsolated {
                guard let now = model.typing else { return }
                model.addTypingStep(back: now.text, now.selection)
                model.typing!.text = text
                model.typing!.selection = selection
                model.typing!.pending = nil
                model.typing!.burstEnd = nil
                model.saveTypingSoon()
            }
        }
        if opensGroup { typing.undo.endUndoGrouping() }
    }

    private func saveTypingSoon() {
        typingPause?.cancel()
        typingPause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.saveTyping() }
        }
    }

    public func selectText(_ range: Range<Int>) {
        guard typing != nil, typing!.selection != range else { return }
        typing!.selection = range
        typing!.pending = nil
        typing!.burstEnd = nil
    }

    /// Puts what is typed so far into the book, and goes on typing.
    public func saveTyping() {
        typingPause?.cancel()
        typing?.burstEnd = nil
        guard let typing, typing.text != typing.saved else { return }
        self.typing!.saved = typing.text
        apply(keepsTyping: true) { EditMutations.setText(in: &$0, slotID: typing.slotID, text: typing.text) }
    }

    public func endTextEditing() {
        typingPause?.cancel()
        guard let typing else { return }
        self.typing = nil
        guard typing.text != typing.original || typing.saved != typing.original, var slot = textSlot(typing.slotID) else { return }
        slot.text = typing.original
        commitText(typing.text, in: slot)
    }

    /// Ends typing and puts the text back as it was.
    public func cancelTextEditing() {
        typingPause?.cancel()
        guard let typing else { return }
        self.typing = nil
        if typing.saved != typing.original {
            apply { EditMutations.setText(in: &$0, slotID: typing.slotID, text: typing.original) }
        }
    }

    /// Ends typing when the box went away or Undo changed its text.
    public func checkTyping() {
        if let typing, textSlot(typing.slotID)?.text != typing.saved { self.typing = nil }
    }

    private func commitText(_ text: StyledText, in slot: TextSlot) {
        var text = text
        // Nothing written: the sample stays.
        if text.string.isEmpty, let sample = slot.placeholder { text.string = sample }
        text = fittingTitle(text, in: slot)
        let pageID = textSlotPageID(slot.id)
        apply {
            EditMutations.setText(in: &$0, slotID: slot.id, text: text)
            if let pageID { self.fitText(in: &$0, pageID: pageID) }
        }
    }

    /// Opens the text editor on the spine title, seeded with what the cover
    /// currently prints — the stored style, or the default look for a book
    /// that has never been restyled.
    public func beginSpineEditing() {
        endTextEditing()
        spineEditingContext = SpineEditorContext(text: ExportPlan.spineText(for: document.book, preset: preset))
    }

    public func commitSpine(_ text: StyledText) {
        apply { EditMutations.setSpineText(in: &$0, text) }
    }

    // MARK: The look of the selected text

    /// The text the format panel is about: as typed so far, or as in the book.
    public var formattedText: StyledText? {
        typing?.text ?? textSlot(selectedTextSlotID)?.text
    }

    /// How the selected letters look, or those typed next; with no cursor in
    /// the text, the whole box. A paragraph looks like its first letter.
    public var selectedFormat: TextFormat {
        guard let typing else { return formattedText?.boxFormat ?? TextFormat() }
        if let pending = typing.pending { return pending }
        let text = typing.text, at = typing.selection.lowerBound
        let paragraph = text.paragraphs(around: at..<at).lowerBound
        // The cursor goes on with the letter before it.
        var format = text.format(at: typing.selection.isEmpty && at > paragraph ? at - 1 : at)
        let first = text.format(at: paragraph)
        format.alignment = first.alignment
        format.lineSpacing = first.lineSpacing
        format.spaceBefore = first.spaceBefore
        format.spaceAfter = first.spaceAfter
        format.indent = first.indent
        format.list = first.list
        return format
    }

    /// Changes the look of the selected letters and paragraphs, of what is
    /// typed next, or of the whole box when no cursor is in it.
    public func changeFormat(_ change: (inout TextFormat) -> Void) {
        let old = selectedFormat
        var new = old
        change(&new)
        guard new != old, !selectedTextSlotIsLocked else { return }
        guard let typing else {
            guard let slot = textSlot(selectedTextSlotID) else { return }
            var text = slot.text
            text.change(from: old, to: new)
            return commitText(text, in: slot)
        }
        let range = typing.text.string.isEmpty ? nil : typing.selection
        defer { if self.typing!.text != typing.text { addTypingStep(back: typing.text, typing.selection) } }
        if typing.selection.isEmpty, range != nil {
            // Paragraphs change at once, letters with the next one typed.
            var paragraph = old
            paragraph.alignment = new.alignment
            paragraph.lineSpacing = new.lineSpacing
            paragraph.spaceBefore = new.spaceBefore
            paragraph.spaceAfter = new.spaceAfter
            paragraph.indent = new.indent
            paragraph.list = new.list
            self.typing!.text.change(from: old, to: paragraph, in: range)
            self.typing!.pending = paragraph == new && typing.pending == nil ? nil : new
        } else {
            self.typing!.text.change(from: old, to: new, in: range)
        }
        saveTyping()
    }

    public func setSelectedDropCap(_ isOn: Bool) {
        changeText { $0.hasDropCap = isOn ? true : nil }
    }

    private func changeText(_ change: (inout StyledText) -> Void) {
        guard !selectedTextSlotIsLocked else { return }
        if typing != nil {
            addTypingStep(back: typing!.text, typing!.selection)
            change(&typing!.text)
            saveTyping()
        } else if let slot = textSlot(selectedTextSlotID) {
            var text = slot.text
            change(&text)
            commitText(text, in: slot)
        }
    }

    /// True when the box looks different from the book's style it follows.
    public var selectedTextDiffersFromRole: Bool {
        selectedRoleStyle.map { $0 != textStyle(selectedTextRole!) } ?? false
    }

    /// The look of the selected box, for its style in the whole book. A size
    /// that only makes the text fit its page isn't part of it.
    private var selectedRoleStyle: TextStyle? {
        guard let role = selectedTextRole, let slot = textSlot(selectedTextSlotID), let text = formattedText else { return nil }
        var style = text.style
        let page = document.book.pages.first { $0.textSlots.contains { $0.id == slot.id } }
        if slot.isBody, page?.fitsText != false { style.pointSizeFactor = textStyle(role).pointSizeFactor }
        return style
    }

    /// Gives all text of the book in this style the look of the selected box.
    public func updateRoleFromSelectedText() {
        guard let role = selectedTextRole, let style = selectedRoleStyle else { return }
        saveTyping()
        setTextStyle(role, style)
    }

    /// A new title in a template's box is set smaller until all of it shows,
    /// unless the user chose the size.
    private func fittingTitle(_ text: StyledText, in slot: TextSlot) -> StyledText {
        guard slot.placeholder != nil, slot.styleRole == .title || slot.styleRole == .heading,
              text.pointSizeFactor == slot.text.pointSizeFactor else { return text }
        var fitted = slot
        fitted.text = text
        let smallest = 8 / (preset.trimSize.height * 72)
        while fitted.text.pointSizeFactor > smallest,
              Preflight.textOverflows(fitted, trimSize: preset.trimSize, style: document.book.style) {
            fitted.text.pointSizeFactor *= 0.95
        }
        return fitted.text
    }

    // MARK: Fitting photos and text to each other

    private func textHeight(_ style: BookStyle) -> TextHeight {
        let trimSize = preset.trimSize
        return { TextMeasure.height(of: $0, width: $1, trimSize: trimSize, style: style) }
    }

    private func fitText(in book: inout Book, pageID: UUID, movesPhotos: Bool = true) {
        EditMutations.fitText(in: &book, pageID: pageID, engine: engine, preset: preset,
                              movesPhotos: movesPhotos, height: textHeight(book.style))
    }

    /// True when the selected page has text that photos and text size can follow.
    public var canFitSelectedPageText: Bool {
        document.book.pages.contains { $0.id == selectedPageID && $0.hasBodyText && !$0.isLocked }
    }

    public var selectedPageFitsText: Bool {
        document.book.pages.contains { $0.id == selectedPageID && $0.hasBodyText && $0.fitsText != false }
    }

    /// On: fits the selected page now and after every change to its text.
    public func setSelectedPageFitsText(_ fits: Bool) {
        guard canFitSelectedPageText, let pageID = selectedPageID else { return }
        apply {
            EditMutations.setFitsText(in: &$0, pageID: pageID, fits)
            self.fitText(in: &$0, pageID: pageID)
        }
    }

    /// Add a default text box to a page and select it. The box is a pinned
    /// freeform overlay.
    public func addTextSlot(toPageID pageID: UUID) {
        let newID = UUID()
        apply { EditMutations.addTextSlot(in: &$0, pageID: pageID, id: newID) }
        guard EditMutations.locateTextSlot(newID, in: document.book) != nil else { return }
        selectedSlotID = nil
        selectedTextSlotID = newID
        selectedPageID = pageID
    }

    /// Convenience: add a text box to the currently selected page.
    public func addTextSlotToSelectedPage() {
        guard let pageID = selectedPageID else { return }
        addTextSlot(toPageID: pageID)
    }

    /// Adds a page of text after the selected page and selects its box.
    public func addTextPage() {
        guard let pageID = selectedPageID else { return }
        let newID = UUID()
        let preset = preset
        apply { EditMutations.addTextPage(in: &$0, after: pageID, id: newID,
                                          engine: self.engine, preset: preset) }
        guard let page = document.book.pages.first(where: { $0.id == newID }) else { return }
        selectPage(newID)
        selectedSlotID = nil
        selectedTextSlotID = page.textSlots.first?.id
    }

    // MARK: New pages beside a page

    /// Inserts an empty page and shows it.
    public func insertPage(beside pageID: UUID, before: Bool) {
        insert([Page(origin: .template(id: "blank"))], beside: pageID, before: before)
    }

    /// Inserts a page of a design, from `templatePages`, and shows it.
    public func insertTemplatePage(_ item: EditMutations.TemplatePage, beside pageID: UUID, before: Bool) {
        insert(item.pages, spread: item.spread, beside: pageID, before: before)
    }

    private func insert(_ pages: [Page], spread: PhotoBookCore.Spread? = nil, beside pageID: UUID, before: Bool) {
        apply { EditMutations.insertPages(pages, spread: spread, in: &$0, beside: pageID, before: before) }
        guard document.book.pages.contains(where: { $0.id == pages[0].id }) else { return }
        deselectSlots()
        selectPage(pages[0].id)
    }

    /// The pages of a design to choose from, and the book to draw them in.
    public func templatePages(of template: StarterTemplate, contentsTitle: String) -> (book: Book, pages: [EditMutations.TemplatePage]) {
        EditMutations.templatePages(of: template, for: document.book, engine: engine, preset: preset, contentsTitle: contentsTitle)
    }

    /// Puts a place for one more photo on a page, and waits for a photo from the tray.
    public func addPhotoPlace(toPageID pageID: UUID, withText: Bool) {
        let slotID = UUID(), preset = preset
        apply { EditMutations.addPhotoPlace(in: &$0, pageID: pageID, slotID: slotID, withText: withText, engine: self.engine, preset: preset) }
        guard photoSlot(slotID) != nil else { return }
        selectPage(pageID)
        selectedTextSlotID = nil
        selectedSlotID = slotID
        beginReplaceSelectedPhoto()
    }

    /// Adds a text box to a page and selects it; photos make room for it.
    public func addTextPlace(toPageID pageID: UUID) {
        let newID = UUID(), preset = preset
        apply { EditMutations.addTextPlace(in: &$0, pageID: pageID, id: newID, engine: self.engine, preset: preset) }
        guard textSlot(newID) != nil else { return }
        selectPage(pageID)
        selectedSlotID = nil
        selectedTextSlotID = newID
    }

    /// True when the selected page's text is longer than its box.
    public var canContinueSelectedPageText: Bool {
        guard let page = document.book.pages.first(where: { $0.id == selectedPageID }), !page.isLocked,
              let slot = page.textSlots.first(where: \.isBody), slot.isUserLocked != true else { return false }
        return TextMeasure.fittingLength(of: slot, trimSize: preset.trimSize, style: document.book.style)
            < (slot.text.string as NSString).length
    }

    /// Carries the selected page's text on over new pages after it.
    public func continueSelectedPageText() {
        guard canContinueSelectedPageText, let pageID = selectedPageID else { return }
        let preset = preset, style = document.book.style
        deselectSlots()
        apply { EditMutations.continueText(in: &$0, pageID: pageID, engine: self.engine, preset: preset) {
            TextMeasure.fittingLength(of: $0, trimSize: preset.trimSize, style: style)
        } }
    }

    /// Chapters open on pages of photos; pages with text have a title already.
    public var canAddChapterTitle: Bool {
        document.book.pages.contains {
            $0.id == selectedPageID && $0.role == .standard && !$0.isLocked && !$0.hasTextLayout && $0.chapterTitle == nil
        }
    }

    /// Puts a chapter title in a framed box on the selected page and selects
    /// it. `title` comes from the UI, in the user's language.
    public func addChapterTitle(_ title: String) {
        guard canAddChapterTitle, let pageID = selectedPageID else { return }
        let id = UUID()
        apply { EditMutations.addChapterTitle(in: &$0, pageID: pageID, id: id, title: title) }
        guard let page = document.book.pages.first(where: { $0.textSlots.contains { $0.id == id } }) else { return }
        selectedSlotID = nil
        selectedTextSlotID = id
        selectedPageID = page.id
    }

    // MARK: Text styles and footer of the whole book

    public func textStyle(_ role: TextRole) -> TextStyle {
        document.book.style.text(role, pageHeight: preset.trimSize.height)
    }

    public func setTextStyle(_ role: TextRole, _ style: TextStyle) {
        let affected = document.book.pages.filter(\.hasBodyText).map(\.id)
        saveTyping()
        apply(keepsTyping: true) {
            EditMutations.setTextStyle(in: &$0, role: role, style)
            // Another font or size needs another amount of room.
            if role == .body || role == .title { for id in affected { self.fitText(in: &$0, pageID: id) } }
        }
    }

    /// The book's footer; what a book without one starts from.
    public var footer: FooterStyle {
        document.book.style.footer
            ?? FooterStyle(pages: document.book.hasContents ? .all : .none, leftName: .section, isDotted: false)
    }

    public func setFooter(_ footer: FooterStyle) {
        apply { $0.style.footer = footer }
    }

    /// The style of the selected text box; nil for the contents list or one styled by hand.
    public var selectedTextRole: TextRole? {
        selectedTextSlotID.flatMap(textSlot)?.styleRole
    }

    public var canSetSelectedTextRole: Bool {
        selectedTextSlotID.flatMap(textSlot).map { $0.isContents != true && $0.isUserLocked != true } ?? false
    }

    public func setSelectedTextRole(_ role: TextRole) {
        guard canSetSelectedTextRole, let id = selectedTextSlotID else { return }
        saveTyping()
        apply(keepsTyping: true) { EditMutations.setTextRole(in: &$0, slotID: id, role) }
    }

    /// Adds a small explanation to the selected page and selects it.
    public func addNote(_ text: String) {
        guard canAddTextToSelectedPage, let pageID = selectedPageID else { return }
        let id = UUID()
        apply { EditMutations.addNote(in: &$0, pageID: pageID, id: id, text: text) }
        guard textSlot(id) != nil else { return }
        selectedSlotID = nil
        selectedTextSlotID = id
    }

    /// The name typed for the footer from the selected page on.
    public var selectedPageSectionName: String {
        document.book.pages.first { $0.id == selectedPageID }?.sectionName ?? ""
    }

    public func setSelectedPageSectionName(_ name: String) {
        guard let pageID = selectedPageID else { return }
        apply { EditMutations.setSectionName(in: &$0, pageID: pageID, name) }
    }

    public var selectedTextIsFramed: Bool {
        guard let id = selectedTextSlotID, let at = EditMutations.locateTextSlot(id, in: document.book) else { return false }
        return document.book.page(at: at.page)?.textSlots[at.slotIndex].isBoxed == true
    }

    public func toggleSelectedTextFrame() {
        guard let id = selectedTextSlotID else { return }
        saveTyping()
        apply(keepsTyping: true) { EditMutations.toggleTextFrame(in: &$0, slotID: id) }
    }

    /// One contents page per book, once there is a chapter to list.
    public var canAddContentsPage: Bool {
        !document.book.hasContents && document.book.hasChapters
    }

    /// Adds the contents page after the cover and shows it. `title` comes from
    /// the UI, in the user's language.
    public func addContentsPage(title: String) {
        guard canAddContentsPage else { return }
        let preset = preset
        deselectSlots()
        apply { self.engine.addContentsPage(to: &$0, title: title, preset: preset) }
        selectPage(document.book.pages.first { $0.textSlots.contains { $0.isContents == true } }?.id)
    }

    /// Re-lays the selected page around text, keeping its photos and text.
    public func applyTextLayout(_ candidate: LayoutCandidate) {
        guard let pageID = selectedPageID, !selectedPageHasLockedText else { return }
        applyAlternative(candidate, to: pageID)
    }

    /// Interior pages only; a spread must be split first.
    public var canDeleteSelectedPage: Bool {
        document.book.pages.contains {
            $0.id == selectedPageID && $0.role == .standard && $0.spreadID == nil
        }
    }

    /// Deletes the selected page (its photos return to the tray) and selects
    /// the page that takes its place.
    public func deleteSelectedPage() {
        guard canDeleteSelectedPage, let pageID = selectedPageID,
              let index = document.book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        deselectSlots()
        apply { EditMutations.deletePage(in: &$0, pageID: pageID) }
        selectPage(document.book.pages[min(index, document.book.pages.count - 1)].id)
    }

    /// Commit a manual move/resize of a text box; locks the slot (no reflow,
    /// so IDs and selection stay stable) — mirror of `setPhotoSlotFrame`.
    public func setTextSlotFrame(_ slotID: UUID, to frame: NormRect) {
        apply { EditMutations.setTextFrame(in: &$0, slotID: slotID, frame: frame) }
    }

    /// Delete the selected text box and clear text selection.
    public func removeSelectedTextSlot() {
        guard let slotID = selectedTextSlotID, !selectedTextSlotIsLocked else { return }
        apply { EditMutations.removeTextSlot(in: &$0, slotID: slotID) }
        selectedTextSlotID = nil
    }

    /// A locked text keeps its place, so its page can't be laid out anew.
    public var selectedPageHasLockedText: Bool {
        document.book.pages.contains { $0.id == selectedPageID && $0.hasUserLockedText }
    }

    public var selectedTextSlotIsLocked: Bool {
        textSlot(selectedTextSlotID)?.isUserLocked == true
    }

    public func toggleSelectedTextSlotLock() {
        guard let slotID = selectedTextSlotID else { return }
        apply { EditMutations.toggleTextSlotLock(in: &$0, slotID: slotID) }
    }

    // MARK: Page lock / reorder

    public func togglePageLock(_ pageID: UUID) {
        apply { EditMutations.togglePageLock(in: &$0, pageID: pageID) }
    }

    public func toggleSelectedPageLock() {
        guard let pageID = selectedPageID else { return }
        togglePageLock(pageID)
    }

    // MARK: Edge style (D3)

    /// Sets the selected page's edge style explicitly, writing a per-page
    /// override AND re-framing the page to the new mode — even when the page or
    /// its slots are locked (an explicit edge-style change overrides the lock
    /// gate). No-op if no page selected or the page is a spread member.
    public func setSelectedPageEdgeStyle(_ style: EdgeStyle,
                                         seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID else { return }
        // Spread members carry sliced double-wide geometry; a single-page
        // candidate would desync them from their partner. Skip.
        guard document.book.pages.first(where: { $0.id == pageID })?.spreadID == nil else { return }
        let preset = preset
        let pageSize = pageSize
        apply { book in
            EditMutations.setPageEdgeStyle(in: &book, pageID: pageID, override: style)
            if let candidate = self.engine.edgeStyleCandidate(for: pageID, in: book,
                                                              edgeStyle: style, preset: preset) {
                EditMutations.applyAlternative(in: &book, candidate: candidate,
                                               pageID: pageID, pageSize: pageSize)
            }
        }
    }

    /// Sets the book-wide edge-style default, re-framing every standard
    /// non-spread page (including locked ones) to its effective mode. Spread
    /// members keep their sliced geometry.
    public func setBookEdgeStyle(_ style: EdgeStyle, seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard style != document.book.style.edgeStyle else { return }
        let preset = preset
        let pageSize = pageSize
        apply { book in
            EditMutations.setBookEdgeStyle(in: &book, style)
            let pageIDs = book.pages.filter { $0.role == .standard && $0.spreadID == nil }.map(\.id)
            for pageID in pageIDs {
                guard let page = book.pages.first(where: { $0.id == pageID }) else { continue }
                let effective = page.edgeStyleOverride ?? style
                if let candidate = self.engine.edgeStyleCandidate(for: pageID, in: book,
                                                                  edgeStyle: effective, preset: preset) {
                    EditMutations.applyAlternative(in: &book, candidate: candidate,
                                                   pageID: pageID, pageSize: pageSize)
                }
            }
        }
    }

    // MARK: Background color

    /// Effective background hex of the selected page (override or book
    /// default); book default when nothing is selected. Drives the picker.
    public var selectedPageEffectiveBackgroundHex: String {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }) else {
            return document.book.style.backgroundColorHex
        }
        return page.effectiveBackgroundHex(bookDefault: document.book.style.backgroundColorHex)
    }

    public var bookBackgroundHex: String { document.book.style.backgroundColorHex }

    /// The book-wide default edge style (applied to any page without its own
    /// `edgeStyleOverride`).
    public var bookEdgeStyle: EdgeStyle { document.book.style.edgeStyle }

    /// The book-wide capture-date direction of the photo sequence.
    public var bookPhotoOrder: PhotoOrder { document.book.style.photoOrder }

    /// Re-sequences every unlocked, non-spread interior page by capture date.
    public func setBookPhotoOrder(_ order: PhotoOrder, seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard order != document.book.style.photoOrder else { return }
        let preset = preset
        let selectedPhoto = selectedSlotPhotoID
        let onBackCover = selectedSlotIsOnBackCover
        apply { $0 = self.engine.resequence($0, order: order, preset: preset, seed: seed) }
        // resequence repaginates, which mints new slot IDs — re-point selection.
        // The back cover is never resequenced, so its selection stays valid.
        if !onBackCover { reselectPhoto(selectedPhoto) }
    }

    public func setSelectedPageBackground(_ hex: String?) {
        guard let pageID = selectedPageID else { return }
        apply { EditMutations.setPageBackground(in: &$0, pageID: pageID, hex: hex) }
    }

    public func setBookBackground(_ hex: String) {
        apply { EditMutations.setBookBackground(in: &$0, hex: hex) }
    }

    public var selectedSlotIsLocked: Bool {
        photoSlot(selectedSlotID)?.isLocked ?? false
    }

    public func toggleSelectedSlotLock() {
        guard let slotID = selectedSlotID else { return }
        apply { EditMutations.togglePhotoSlotLock(in: &$0, slotID: slotID) }
    }

    // MARK: Photo emphasis (userWeight)

    /// Step for Bigger/Smaller; larger, repeatable step for Make key.
    private static let weightStep = 1
    private static let keyStep = 2

    /// PhotoID bound to the currently selected photo slot, if any.
    private var selectedSlotPhotoID: PhotoID? {
        photoSlot(selectedSlotID)?.photoID
    }

    /// Effective layout weight of the selected slot's photo (userWeight if set,
    /// else importance-derived). nil when no photo is selected.
    public var selectedPhotoWeight: Int? {
        guard let photoID = selectedSlotPhotoID,
              let ref = document.book.photoLibrary.first(where: { $0.id == photoID }) else { return nil }
        return ref.userWeight ?? ImportanceWeight.weight(forImportance: ref.importance)
    }

    public var selectedPhotoCanGrow: Bool {
        !selectedSlotIsOnBackCover
            && (selectedPhotoWeight ?? ImportanceWeight.maxWeight) < ImportanceWeight.maxWeight
    }

    public var selectedPhotoCanShrink: Bool {
        !selectedSlotIsOnBackCover && (selectedPhotoWeight ?? 1) > 1
    }

    public func makeSelectedPhotoBigger() { adjustSelectedPhotoWeight(by: Self.weightStep) }
    public func makeSelectedPhotoSmaller() { adjustSelectedPhotoWeight(by: -Self.weightStep) }

    /// Photos on the page holding the selected slot.
    private var selectedSlotPagePhotoCount: Int {
        guard let pageID = selectedSlotID.flatMap(photoSlotPageID),
              let page = document.book.pages.first(where: { $0.id == pageID }) else { return 0 }
        return page.photoSlots.filter { $0.photoID != nil }.count
    }

    /// Make key has to change what's on screen, so it's only offered while the
    /// photo has companions on a page reflow may rewrite.
    public var selectedPhotoCanBecomeKey: Bool {
        selectedPhotoCanGrow && canDecreaseSelectedPageDensity && selectedSlotPagePhotoCount > 1
    }

    /// Raises the photo's weight by at least `keyStep`, far enough to cost its
    /// page a photo, and reflows from that page so the photo and the view both
    /// stay put.
    public func makeSelectedPhotoKey(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard !selectedSlotIsOnBackCover,
              let photoID = selectedSlotPhotoID,
              let pageID = selectedSlotID.flatMap(photoSlotPageID),
              let ref = document.book.photoLibrary.first(where: { $0.id == photoID }) else { return }
        let current = ref.userWeight ?? ImportanceWeight.weight(forImportance: ref.importance)
        let target = ImportanceWeight.weight(shrinkingPageOf: selectedSlotPagePhotoCount,
                                             atLeast: current + Self.keyStep)
        guard target != ref.userWeight else { return }
        let preset = preset
        apply {
            if let i = $0.photoLibrary.firstIndex(where: { $0.id == photoID }) {
                $0.photoLibrary[i].userWeight = target
            }
            $0 = self.engine.repaginate($0, fromPageID: pageID, holding: photoID,
                                        preset: preset, seed: seed)
        }
        reselectPhoto(photoID)
    }

    private func adjustSelectedPhotoWeight(by delta: Int,
                                           seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard !selectedSlotIsOnBackCover,
              let photoID = selectedSlotPhotoID,
              let ref = document.book.photoLibrary.first(where: { $0.id == photoID }) else { return }
        let current = ref.userWeight ?? ImportanceWeight.weight(forImportance: ref.importance)
        let target = min(max(current + delta, 1), ImportanceWeight.maxWeight)
        // No-op only when the weight is already materialized at the target,
        // so pushing against a bound (e.g. Smaller at 1) still pins userWeight.
        guard target != ref.userWeight else { return }
        let preset = preset
        apply {
            if let i = $0.photoLibrary.firstIndex(where: { $0.id == photoID }) {
                $0.photoLibrary[i].userWeight = target
            }
            $0 = self.engine.repaginateBook($0, preset: preset, seed: seed)
        }
        // repaginateBook mints new slot IDs — re-point selection to the photo.
        reselectPhoto(photoID)
    }

    // MARK: Manual placement

    /// Commit a manual move or resize of a photo slot. Writes the frame and
    /// locks the slot; no reflow, so slot IDs and selection are stable.
    public func setPhotoSlotFrame(_ slotID: UUID, to frame: NormRect) {
        apply { EditMutations.setFrame(in: &$0, slotID: slotID, frame: frame) }
    }

    /// Return the selected photo to automatic layout: unlock its slot and
    /// reshuffle just its page. Note: a page only reshuffles if it has no other
    /// locked slots (engine `isReshuffleable`); otherwise the unlock still takes
    /// effect and the photo re-flows on the next full reshuffle.
    public func resetSelectedPhotoToAutoLayout(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let slotID = selectedSlotID,
              let loc = EditMutations.locatePhotoSlot(slotID, in: document.book) else { return }
        // The back cover has no engine layout to return to, so unlocking IS the
        // whole reset there — reshuffling would relayout unrelated pages.
        guard case .page(let pageIndex) = loc.page else {
            apply { EditMutations.setPhotoSlotLock(in: &$0, slotID: slotID, isLocked: false) }
            return
        }
        let pageID = document.book.pages[pageIndex].id
        let photoID = selectedSlotPhotoID
        let preset = preset
        apply {
            EditMutations.setPhotoSlotLock(in: &$0, slotID: slotID, isLocked: false)
            $0 = self.engine.reshuffle($0, scope: .page(pageID), preset: preset, seed: seed)
        }
        reselectPhoto(photoID)
    }

    public func movePages(fromStandardOffsets source: IndexSet, toStandardOffset destination: Int) {
        apply { EditMutations.movePages(in: &$0, fromStandardOffsets: source, toStandardOffset: destination) }
    }

    // MARK: Template switch

    func applyAlternative(_ candidate: LayoutCandidate, to pageID: UUID) {
        let pageSize = pageSize
        apply {
            EditMutations.applyAlternative(in: &$0, candidate: candidate, pageID: pageID, pageSize: pageSize)
            // The user picked where the photos go; only the size may follow.
            self.fitText(in: &$0, pageID: pageID, movesPhotos: false)
        }
    }

    func applySelectedPageAlternative(_ candidate: LayoutCandidate) {
        guard let pageID = selectedPageID else { return }
        applyAlternative(candidate, to: pageID)
    }

    // MARK: Engine operations (seeds default to the app layer's random — D10)

    public func reshuffleBook(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        let preset = preset
        apply { $0 = self.engine.reshuffle($0, scope: .book, preset: preset, seed: seed) }
    }

    public func reshuffleSelectedPage(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID else { return }
        let preset = preset
        apply { $0 = self.engine.reshuffle($0, scope: .page(pageID), preset: preset, seed: seed) }
    }

    /// Whether the selected page can go to another layout. Covers, locked and
    /// empty pages report false instead of exposing an action that does nothing.
    public var canTryAnotherSelectedLayout: Bool { selectedPageID.map(canShuffleLayout(of:)) ?? false }

    /// The same for any page. Two-page layouts exist for a few photo counts only.
    public func canShuffleLayout(of pageID: UUID) -> Bool {
        guard let page = document.book.pages.first(where: { $0.id == pageID }), page.canShuffleLayout else { return false }
        guard let spreadID = page.spreadID else { return true }
        return engine.spreadLayoutOptions(for: spreadID, in: document.book, preset: preset).contains { .template(id: $0.id) != page.origin }
    }

    /// Applies the next visibly different layout. Unlike a random reshuffle
    /// this cannot accidentally reproduce the current one.
    public func tryAnotherSelectedLayout() {
        guard canTryAnotherSelectedLayout, let pageID = selectedPageID else { return }
        let preset = preset
        deselectSlots()
        apply {
            EditMutations.shuffleLayout(in: &$0, pageID: pageID, engine: self.engine, preset: preset, height: self.textHeight($0.style))
            self.fitText(in: &$0, pageID: pageID, movesPhotos: false)
        }
    }

    /// `tryAnotherSelectedLayout` for a page that need not be selected yet.
    public func shuffleLayout(of pageID: UUID) {
        selectPage(pageID)
        tryAnotherSelectedLayout()
    }

    // MARK: Per-page density stepper (Phase B)

    /// Whether the selected standard reshuffleable page can absorb one more
    /// photo from its downstream reshuffleable run.
    public var canIncreaseSelectedPageDensity: Bool {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }),
              page.role == .standard, page.spreadID == nil, !page.isLocked,
              page.photoSlots.allSatisfy({ !$0.isLocked }),
              page.textSlots.allSatisfy({ !$0.isLocked }) else { return false }
        // There must be at least one downstream reshuffleable standard page
        // whose run collectively has more photos than the target page alone.
        // The run boundary mirrors `BookEngine.repaginate`: it stops at the
        // cover, locks, AND spread members — otherwise this would over-count.
        let pages = document.book.pages
        guard let idx = pages.firstIndex(where: { $0.id == pageID }) else { return false }
        let currentCount = page.photoSlots.count
        var runPhotoCount = 0
        var i = idx
        while i < pages.count,
              pages[i].role == .standard,
              pages[i].spreadID == nil,
              !pages[i].isLocked,
              pages[i].photoSlots.allSatisfy({ !$0.isLocked }),
              pages[i].textSlots.allSatisfy({ !$0.isLocked }) {
            runPhotoCount += pages[i].photoSlots.compactMap(\.photoID).count
            i += 1
        }
        return runPhotoCount > currentCount
    }

    /// Whether the selected standard reshuffleable page can shed one photo
    /// downstream (its current photo count is > 1).
    public var canDecreaseSelectedPageDensity: Bool {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }),
              page.role == .standard, page.spreadID == nil, !page.isLocked,
              page.photoSlots.allSatisfy({ !$0.isLocked }),
              page.textSlots.allSatisfy({ !$0.isLocked }) else { return false }
        return page.photoSlots.count > 1
    }

    public func increaseSelectedPageDensity(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID else { return }
        let photoID = selectedSlotPhotoID
        let preset = preset
        apply { $0 = self.engine.repaginate($0, fromPageID: pageID, delta: +1,
                                             preset: preset, seed: seed) }
        reselectPhoto(photoID)
    }

    public func decreaseSelectedPageDensity(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID else { return }
        let photoID = selectedSlotPhotoID
        let preset = preset
        apply { $0 = self.engine.repaginate($0, fromPageID: pageID, delta: -1,
                                             preset: preset, seed: seed) }
        reselectPhoto(photoID)
    }

    /// Restores the selected page to the book's defaults: clears its background
    /// and edge-style overrides, clears userWeight on its photos, and
    /// re-paginates. One undoable step; selection follows the photo across the
    /// reflow.
    public func resetSelectedPageToDefault(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID else { return }
        let photoID = selectedSlotPhotoID
        let preset = preset
        apply {
            EditMutations.setPageBackground(in: &$0, pageID: pageID, hex: nil)
            EditMutations.setPageEdgeStyle(in: &$0, pageID: pageID, override: nil)
            if let pIdx = $0.pages.firstIndex(where: { $0.id == pageID }) {
                for slot in $0.pages[pIdx].photoSlots {
                    if let pid = slot.photoID,
                       let i = $0.photoLibrary.firstIndex(where: { $0.id == pid }) {
                        $0.photoLibrary[i].userWeight = nil
                    }
                }
            }
            $0 = self.engine.repaginateBook($0, preset: preset, seed: seed)
        }
        reselectPhoto(photoID)
    }

    /// Re-lays the selected page at `count` photos using `candidate`, in ONE
    /// undoable step: when `count` differs from the current photo count,
    /// `repaginate` first reflows the downstream run to free/absorb photos
    /// (locked pages, locked slots, and spreads are never touched), then the
    /// chosen layout is applied. Same count → just swap the layout.
    public func applyLayoutOption(count: Int, candidate: LayoutCandidate,
                                  seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID,
              let current = document.book.pages.first(where: { $0.id == pageID })?.photoSlots.count
        else { return }
        let preset = preset
        let pageSize = pageSize
        apply { book in
            if count != current {
                book = self.engine.repaginate(book, fromPageID: pageID, delta: count - current,
                                              preset: preset, seed: seed)
            }
            EditMutations.applyAlternative(in: &book, candidate: candidate,
                                           pageID: pageID, pageSize: pageSize)
        }
    }

    // MARK: Spread convert / revert (Phase C)

    /// True when the selected page is a spread member (either half).
    var selectedPageIsSpreadMember: Bool {
        guard let pageID = selectedPageID else { return false }
        return document.book.pages.first(where: { $0.id == pageID })?.spreadID != nil
    }

    /// True when the selected standard reshuffleable page is eligible for
    /// conversion to a spread: it must be interior, not already a spread
    /// member, and its facing partner must also be standard and reshuffleable.
    public var canConvertSelectedToSpread: Bool {
        guard let pageID = selectedPageID,
              let idx = document.book.pages.firstIndex(where: { $0.id == pageID }) else { return false }
        let page = document.book.pages[idx]
        // Must be interior standard non-spread reshuffleable page.
        guard page.role == .standard,
              page.spreadID == nil,
              idx > 0,                   // not the cover
              !page.isLocked,
              page.photoSlots.allSatisfy({ !$0.isLocked }),
              page.textSlots.allSatisfy({ !$0.isLocked }) else { return false }
        // Find the facing pair for this page and check the partner.
        let spreads = SpreadPairing.spreads(for: document.book.pages)
        guard let row = spreads.first(where: { $0.left == idx || $0.right == idx }) else { return false }
        // The left page of the row is the leftPageID for convertToSpread.
        // The right page in the row must exist and also be standard/reshuffleable/non-spread.
        guard let leftIdx = row.left, let rightIdx = row.right else { return false }
        let leftPage = document.book.pages[leftIdx]
        let rightPage = document.book.pages[rightIdx]
        guard leftPage.role == .standard, leftPage.spreadID == nil,
              !leftPage.isLocked,
              leftPage.photoSlots.allSatisfy({ !$0.isLocked }),
              leftPage.textSlots.allSatisfy({ !$0.isLocked }),
              rightPage.role == .standard, rightPage.spreadID == nil,
              !rightPage.isLocked,
              rightPage.photoSlots.allSatisfy({ !$0.isLocked }),
              rightPage.textSlots.allSatisfy({ !$0.isLocked }) else { return false }
        // Both pages must have at least one photo between them.
        let hasPhotos = (leftPage.photoSlots + rightPage.photoSlots).contains { $0.photoID != nil }
        return hasPhotos
    }

    /// True when the selected page (or its spread partner) is a spread member,
    /// meaning the spread can be reverted to two independent pages.
    public var canRevertSelectedSpread: Bool {
        selectedPageIsSpreadMember
    }

    /// Converts the selected page's facing pair into a first-class spread.
    /// Resolves the selected page to the left page of its facing row, then
    /// delegates to the engine. No-op when ineligible.
    public func convertSelectedSpread(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID,
              let idx = document.book.pages.firstIndex(where: { $0.id == pageID }) else { return }
        // Resolve the left page of the facing row.
        let spreads = SpreadPairing.spreads(for: document.book.pages)
        guard let row = spreads.first(where: { $0.left == idx || $0.right == idx }),
              let leftIdx = row.left else { return }
        let leftID = document.book.pages[leftIdx].id
        let preset = preset
        let spreadCountBefore = document.book.spreads.count
        apply { $0 = self.engine.convertToSpread($0, leftPageID: leftID, preset: preset, seed: seed) }
        // convertToSpread mints FRESH member-page IDs, so the old selection is
        // dead and apply()'s internal refreshAlternatives ran against it. The
        // new spread is appended to book.spreads — re-point selection at its
        // left member and refresh so the spread-template strip renders.
        // (Not reselectPhoto: the cover duplicates the lead photo, so a photo
        // scan can land on the cover instead of the new member page.)
        guard document.book.spreads.count > spreadCountBefore,
              let sid = document.book.spreads.last?.id,
              let member = document.book.pages.first(where: { $0.spreadID == sid && $0.half == .left })
        else { return }
        selectedPageID = member.id
        refreshAlternatives()
    }

    /// Reverts the spread containing the selected page back to two independent
    /// standard pages. No-op when the selected page is not a spread member.
    public func revertSelectedSpread(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        guard let pageID = selectedPageID,
              let sid = document.book.pages.first(where: { $0.id == pageID })?.spreadID else { return }
        let preset = preset
        apply { $0 = self.engine.revertSpread($0, spreadID: sid, preset: preset, seed: seed) }
    }

    public func placeRemaining(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        let preset = preset
        apply { $0 = self.engine.placeRemaining($0, preset: preset, seed: seed) }
    }

    func refreshAlternatives() {
        guard let pageID = selectedPageID,
              let page = document.book.pages.first(where: { $0.id == pageID }) else {
            alternativeCandidates = []
            layoutOptionsByCount = []
            textLayoutOptions = []
            spreadTemplateOptions = []
            return
        }
        alternativeCandidates = engine.alternatives(for: pageID, in: document.book,
                                                    preset: preset, limit: 8)
        layoutOptionsByCount = engine.layoutOptions(for: pageID, in: document.book, preset: preset)
        textLayoutOptions = engine.textLayouts(for: pageID, in: document.book, preset: preset,
                                               height: textHeight(document.book.style))
        if let spreadID = page.spreadID {
            spreadTemplateOptions = engine.spreadLayoutOptions(for: spreadID, in: document.book,
                                                               preset: preset)
        } else {
            spreadTemplateOptions = []
        }
    }

    // MARK: - Spread template strip (Task B5)

    /// Applies spread template `templateID` to the selected page's spread.
    /// No-op when no page is selected or the selection isn't a spread member
    /// (the engine additionally no-ops on a photo-count mismatch or an
    /// unknown template id — see `BookEngine.applySpreadTemplate`).
    public func applySpreadTemplate(_ templateID: String) {
        guard let pageID = selectedPageID,
              let spreadID = document.book.pages.first(where: { $0.id == pageID })?.spreadID
        else { return }
        let preset = preset
        apply { $0 = self.engine.applySpreadTemplate(templateID, to: spreadID, in: $0, preset: preset) }
    }

    // MARK: Missing photos (sweep is NOT undoable — D8)

    /// Marks vanished photos: file refs via bookmark checks off the main
    /// actor; PhotoKit refs via a 32-px thumbnail probe where ONLY
    /// `assetUnavailable` counts (permission/transient errors never do).
    /// Runs with `undoManager: nil` — it records filesystem reality, not a
    /// user edit (D8).
    public func runMissingPhotoSweep() async {
        let library = document.book.photoLibrary
        var gone = await Task.detached(priority: .utility) {
            MissingPhotoSweep.stalePhotoIDs(in: library, fileExists: MissingPhotoSweep.fileExists(for:))
        }.value
        for ref in library where !ref.isMissing {
            guard case .photoKit = ref.source else { continue }
            do {
                _ = try await photoKitProvider.thumbnail(for: ref, maxPixelSize: 32)
            } catch let error as PhotoProviderError {
                if case .assetUnavailable = error { gone.insert(ref.id) }
            } catch {
                // Transient (network, cancellation): not proof of deletion.
            }
        }
        guard !gone.isEmpty else { return }
        document.mutate({ EditMutations.markMissing(in: &$0, photoIDs: gone) }, undoManager: nil)
    }

    /// Relinks every missing file-sourced photo whose filename appears in
    /// `folder`: fresh bookmark + `MetadataReader` re-read, committed under
    /// the ORIGINAL `PhotoID` in one undoable mutation (D8). Returns the
    /// number of photos relinked.
    @discardableResult
    public func relinkMissingPhotos(toFolder folder: URL) -> Int {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []
        let missing = document.book.photoLibrary.filter(\.isMissing)
        let matches = RelinkMatcher.matches(missing: missing, folderContents: contents,
                                            filenameForRef: MissingPhotoSweep.rememberedFilename(for:))
        var freshRefs: [PhotoID: PhotoRef] = [:]
        for (photoID, url) in matches {
            guard let bookmark = MissingPhotoSweep.makeBookmark(for: url),
                  let fresh = try? MetadataReader.photoRef(forFileAt: url, bookmark: bookmark)
            else { continue }
            freshRefs[photoID] = fresh
        }
        guard !freshRefs.isEmpty else { return 0 }
        apply { book in
            for (photoID, fresh) in freshRefs {
                EditMutations.relinkPhoto(in: &book, photoID: photoID, with: fresh)
            }
        }
        return freshRefs.count
    }

    public func removeMissingPhoto(_ photoID: PhotoID) {
        apply { EditMutations.removePhotoFromBook(in: &$0, photoID: photoID) }
    }

    // MARK: Book format (spec "Preset switch after creation")

    /// Switches the book's print preset. Same aspect class → instant:
    /// only `presetID` changes; layouts live in normalized 0–1 page
    /// space, so every page rescales untouched. Cross-class → one engine
    /// pass relayouts every reshuffleable page under the new preset
    /// (locked pages and the cover stay byte-identical per the engine's
    /// guarantee), and exactly those untouched pages are flagged in
    /// `pagesNeedingReview` — their frames were designed for the old
    /// aspect class, so the user should look at them. `presetID` updates
    /// in both branches; one undo step restores presetID + pages together
    /// and empties the review set (it is keyed to the new presetID — see
    /// `pagesNeedingReview`).
    public func changePreset(to newPreset: PrintPreset, seed: UInt64 = UInt64.random(in: .min ... .max)) {
        let oldPreset = preset
        guard newPreset.id != oldPreset.id else { return }
        if newPreset.aspectClass == oldPreset.aspectClass {
            apply { $0.presetID = newPreset.id }
            return
        }
        let frozen = EditMutations.reshuffleFrozenPageIDs(in: document.book)
        apply {
            var relaid = self.engine.reshuffle($0, scope: .book, preset: newPreset, seed: seed)
            relaid.presetID = newPreset.id   // reshuffle never touches presetID
            $0 = relaid
        }
        reviewSet = frozen
        reviewPresetID = newPreset.id
    }

    // MARK: Live preflight (Plan 6, D12)

    @ObservationIgnored private let preflightDebouncer: Debouncer

    /// Latest debounced `Preflight.check` result; drives the sidebar's
    /// yellow warning badges and stays warm for the export flow.
    private(set) var preflightIssues: [PreflightIssue] = []

    /// Page indexes carrying at least one non-blocking warning.
    public var pageIndexesWithWarnings: Set<Int> {
        PreflightSummary(issues: preflightIssues).pageIndexesWithWarnings
    }

    /// Browser calls this on every book change; bursts coalesce into one
    /// check half a second after the last edit.
    public func schedulePreflight() {
        preflightDebouncer.schedule { [weak self] in self?.runPreflightNow() }
    }

    /// Synchronous check — also the initial kick when the browser appears.
    public func runPreflightNow() {
        preflightIssues = Preflight.check(document.book, preset: preset)
    }

    /// Blank-pads the book to the preset's minimum page count (the
    /// preflight offer for `pageCountOutOfRange`). Undoable like every edit.
    public func padToMinimumPages() {
        let preset = preset
        apply { ExportPadding.padToMinimum(in: &$0, preset: preset) }
        runPreflightNow()
    }

    // MARK: The one mutation funnel (D1)

    /// `keepsTyping`: for changes to the text being typed. Any other change
    /// ends typing first, or it would work on a book without the last words.
    private func apply(keepsTyping: Bool = false, _ transform: (inout Book) -> Void) {
        if !keepsTyping { endTextEditing() }
        let before = document.book
        document.mutate({
            transform(&$0)
            $0.refreshContents()
        }, undoManager: undoManager)
        // Editing or reshuffling a flagged page also resolves its review
        // flag (the spec's "review" is satisfied by any deliberate user
        // action on the page).
        if !reviewSet.isEmpty, document.book != before {
            for page in document.book.pages
            where reviewSet.contains(page.id)
                && before.pages.first(where: { $0.id == page.id }) != page {
                reviewSet.remove(page.id)
            }
        }
        refreshAlternatives()
        // A new style or a refit may have changed the text being typed.
        if keepsTyping, let slot = textSlot(typing?.slotID) {
            // Steps from before a new style would bring the old one back.
            if typing!.text != slot.text { typing!.undo.removeAllActions() }
            typing!.text = slot.text
            typing!.saved = slot.text
        }
    }
}
