import AppSupport
import EditCore
import ExportFeature
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SetupFeature
import SwiftUI
#if os(macOS)
import AppKit
#endif

private enum EditorZoomMode: Equatable {
    case fitSpread
    case percentage(Int)
}

private extension EditorZoomMode {
    var percentageValue: Int? {
        if case .percentage(let value) = self { return value }
        return nil
    }
}

/// Presentation-only workspace behind the book. "Transparent" uses the
/// familiar checkerboard convention; it does not alter exported pages.
private struct EditorCanvasBackground: View {
    let mode: String
    let customColor: Color

    var body: some View {
        switch mode {
        case "black": Color.black
        case "clear": checkerboard
        case "custom": customColor
        default: Color.white
        }
    }

    private var checkerboard: some View {
        Canvas { context, size in
            let cell: CGFloat = 18
            let columns = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for row in 0..<rows {
                for column in 0..<columns {
                    let color = (row + column).isMultiple(of: 2)
                        ? Color(white: 0.82) : Color(white: 0.96)
                    context.fill(Path(CGRect(x: CGFloat(column) * cell,
                                             y: CGFloat(row) * cell,
                                             width: cell, height: cell)),
                                 with: .color(color))
                }
            }
        }
    }
}

/// Sizes the document itself at the requested zoom, rather than applying a
/// visual scale transform. That keeps PageView geometry, hit testing, resize
/// handles, and text rendering in the same coordinate system.
private struct ZoomableEditorCanvas<Content: View>: View {
    @Binding var mode: EditorZoomMode
    @Binding var effectivePercentage: Double
    let trimSize: SizeInches
    let pageCount: Int
    let extraWidthInches: Double
    /// A click on a page or around it, but on no photo or text.
    let onTapBackground: () -> Void
    @ViewBuilder let content: () -> Content
    @GestureState private var pinchScale = 1.0

    var body: some View {
        GeometryReader { proxy in
            let documentInches = CGSize(width: trimSize.width * Double(pageCount) + extraWidthInches,
                                        height: trimSize.height)
            let baseSize = size(for: mode, documentInches: documentInches,
                                viewport: proxy.size)
            let displaySize = CGSize(width: baseSize.width * pinchScale,
                                     height: baseSize.height * pinchScale)
            ScrollView([.horizontal, .vertical]) {
                content()
                    .frame(width: displaySize.width, height: displaySize.height)
                    // One shadow for the page, not one for each letter on it.
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                    .padding(32)
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onTapBackground)
            }
            .scrollIndicators(mode == .fitSpread ? .hidden : .automatic)
            .onChange(of: baseSize.width, initial: true) { _, width in
                effectivePercentage = width / max(1, documentInches.width * 72) * 100
            }
            .animation(.easeInOut(duration: 0.22), value: mode)
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($pinchScale) { value, state, _ in
                        state = value.magnification
                    }
                    .onEnded { value in
                        let naturalWidth = max(1, documentInches.width * 72)
                        let startingPercent = baseSize.width / naturalWidth * 100
                        let result = min(800, max(10,
                            Int((startingPercent * value.magnification).rounded())))
                        mode = .percentage(result)
                    }
            )
        }
    }

    private func size(for mode: EditorZoomMode, documentInches: CGSize,
                      viewport: CGSize) -> CGSize {
        switch mode {
        case .fitSpread:
            let available = CGSize(width: max(1, viewport.width - 64),
                                   height: max(1, viewport.height - 64))
            let scale = min(available.width / documentInches.width,
                            available.height / documentInches.height)
            return CGSize(width: documentInches.width * scale,
                          height: documentInches.height * scale)
        case .percentage(let percent):
            let pointsPerInch = 72.0 * Double(percent) / 100.0
            return CGSize(width: documentInches.width * pointsPerInch,
                          height: documentInches.height * pointsPerInch)
        }
    }

}

/// The editing browser: Plan 4's spread browser + the full v1 light-edit
/// loop. All edits go through `BookEditorModel` (D1); this view owns only
/// presentation state (tray/reorder/relink visibility).
///
/// macOS and regular-width iPad: `NavigationSplitView` — reorderable page
/// thumbnails (cover pinned), editable spread detail, template strip below,
/// photo tray as a trailing inspector (macOS) or trailing panel (iOS).
/// Compact iPhone: vertical page scroll with editable pages, bottom-sheet
/// tray, reorder + zoom behind explicit buttons (D14).
public struct BookBrowserView: View {
    @ObservedObject var document: BookDocument
    let imageStore: any ImageStore
    let editor: BookEditorModel
    let exportModel: ExportModel

    public init(document: BookDocument, imageStore: any ImageStore,
                editor: BookEditorModel, exportModel: ExportModel) {
        self.document = document
        self.imageStore = imageStore
        self.editor = editor
        self.exportModel = exportModel
    }

    @Environment(\.undoManager) private var undoManager
    @State private var showTray = false
    /// The format panel opens with the first text selected, unless the user
    /// closed it, and then stays, so the page doesn't move with each selection.
    @State private var showFormat = false
    @State private var formatClosedByUser = false
    @State private var showRelinkSheet = false
    @State private var showPresetPicker = false
    @State private var templatePageTarget: TemplatePageTarget?
    @State private var showTextStyles = false
    @State private var showSectionName = false
    @State private var sectionName = ""
    @State private var showCanvasColorPicker = false
    @AppStorage("editor-canvas-background-mode") private var canvasBackgroundMode = "white"
    @AppStorage("editor-canvas-background-color") private var canvasBackgroundHex = "#D9D9D9"
    @State private var zoomMode: EditorZoomMode = .fitSpread
    @State private var effectiveZoomPercentage = 100.0
    /// "Books and purchases": the iOS Book menu; on the Mac, the app menu
    /// reads it through the focused value below.
    @Environment(\.openProfile) private var openProfile
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var zoomedPage: ZoomTarget?
    @State private var showReorderSheet = false
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    @State private var splitSettled = false
    @State private var splitBuild = 0
    #endif

    private var book: Book { document.book }

    public var body: some View {
        @Bindable var editor = editor
        Group {
            #if os(macOS)
            splitBrowser
            #else
            if horizontalSizeClass == .regular {
                splitBrowser
            } else {
                compactBrowser
                    .safeAreaInset(edge: .top, spacing: 0) { FontNotice(fonts: book.fontNames) }
            }
            #endif
        }
        #if os(iOS)
        // A page zoom opened on the folded display must not pop back up the
        // next time the device folds (e.g. over the export flow).
        .onChange(of: horizontalSizeClass) { _, sizeClass in
            if sizeClass != .compact { zoomedPage = nil }
            editor.endTextEditing()
        }
        #endif
        .environment(editor)
        .onAppear {
            editor.undoManager = undoManager
            exportModel.willBegin = { [weak editor] in editor?.endTextEditing() }
            #if os(iOS)
            editor.selectFirstPageIfNeeded()
            #endif
        }
        .onChange(of: undoManager) { editor.undoManager = $1 }
        // Replace mode is a dead end if the tray is hidden — surface it so the
        // user can pick a swap-in photo (or pull a new one from the library).
        .onChange(of: editor.isReplacing) { _, replacing in
            if replacing { showTray = true }
        }
        .onChange(of: editor.selectedTextSlotID) { _, selected in
            if isCompact {
                if selected == nil { showFormat = false }
            } else if selected != nil, !showFormat, !formatClosedByUser {
                // Not at once: the page would move away under a double-click.
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if editor.selectedTextSlotID != nil, !formatClosedByUser { showFormat = true }
                }
            }
        }
        // What is typed is in the book before the app may be put away.
        .onChange(of: scenePhase) { _, phase in if phase != .active { editor.saveTyping() } }
        .onDisappear { editor.endTextEditing() }
        .task { await editor.runMissingPhotoSweep() }
        .task { editor.runPreflightNow() }
        .onChange(of: document.book) {
            editor.checkTyping()
            editor.schedulePreflight()
        }
        // With an editor sheet or "Books and purchases" open, Export… and
        // "Books and Purchases…" would open behind it (or once it closes).
        .focusedSceneValue(\.exportModel, editorSheetOpen || openProfile?.isPresented == true ? nil : exportModel)
        .focusedSceneValue(\.editorSheetOpen, editorSheetOpen)
        .exportFlow(model: exportModel, editor: editor)
        .sheet(item: $editor.cropEditingContext) { context in
            CropEditorView(context: context, imageStore: imageStore)
                .environment(editor)
        }
        .sheet(item: $editor.spineEditingContext) { context in
            SpineEditorView(context: context, trimHeightInches: editor.preset.trimSize.height)
                .environment(editor)
        }
        .sheet(isPresented: $showRelinkSheet) {
            RelinkView(document: document)
                .environment(editor)
        }
        .sheet(item: $templatePageTarget) { target in
            TemplatePageSheet(target: target, editor: editor, imageStore: imageStore)
        }
        .sheet(isPresented: $showPresetPicker) {
            PresetPickerView()
                .environment(editor)
        }
        .sheet(isPresented: $showTextStyles) {
            TextStylesView(document: document)
                .environment(editor)
        }
        .alert(Text("Section Name", bundle: .module), isPresented: $showSectionName) {
            TextField(String(localized: "Section Name", bundle: .module), text: $sectionName)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            Button(String(localized: "Done", bundle: .module)) { editor.setSelectedPageSectionName(sectionName) }
        } message: {
            Text("The footer shows this name from the selected page on. Leave it empty to use the chapter title.", bundle: .module)
        }
    }

    /// The page list of a phone, where typing and formatting have sheets.
    private var isCompact: Bool {
        #if os(iOS)
        horizontalSizeClass != .regular
        #else
        false
        #endif
    }

    private enum SidePanel { case format, tray }

    /// What stands beside the page: a selected text brings its format panel
    /// before the photos, replacing a photo brings the photos.
    private var sidePanel: SidePanel? {
        if showFormat, !editor.isReplacing, editor.selectedTextSlotID != nil || !showTray { return .format }
        return showTray ? .tray : nil
    }

    private func toggleFormat() {
        formatClosedByUser = sidePanel == .format
        showFormat = !formatClosedByUser
        if showFormat, editor.selectedTextSlotID == nil { showTray = false }
    }

    private func closeFormat() {
        showFormat = false
        formatClosedByUser = true
    }

    @ViewBuilder private var sidePanelView: some View {
        if sidePanel == .tray {
            trayView
        } else {
            #if os(macOS)
            FormatPanel(document: document, editor: editor)
            #else
            FormatPanel(document: document, editor: editor, onClose: closeFormat)
            #endif
        }
    }

    /// A sheet of the editor covers the window.
    private var editorSheetOpen: Bool {
        var open = editor.cropEditingContext != nil || editor.spineEditingContext != nil || (isCompact && (editor.typing != nil || showFormat))
            || showRelinkSheet || showPresetPicker || templatePageTarget != nil || showTextStyles || showSectionName
        #if os(iOS)
        open = open || showReorderSheet
        #endif
        return open
    }

    // MARK: Selection binding (sidebar/list selection lives on the model)

    private var pageSelection: Binding<UUID?> {
        // A two-page photo has one row, tagged with its left page.
        Binding(get: { pairedPages(of: editor.selectedPageID).first?.id ?? editor.selectedPageID },
                set: { editor.selectPage($0) })
    }

    // MARK: Editing interactions (wired into PageView per D3)

    private var editingInteractions: PageEditingInteractions {
        var interactions = PageEditingInteractions(
            onTapPhotoSlot: { editor.tapPhotoSlot($0) },
            onDoubleTapPhotoSlot: { editor.beginCropEditing($0) },
            onTapTextSlot: { editor.tapTextSlot($0) },
            onDoubleTapTextSlot: { editor.beginTextEditing($0) },
            onSetPhotoSlotFrame: { slotID, frame in editor.setPhotoSlotFrame(slotID, to: frame) },
            onSetTextSlotFrame: { slotID, frame in editor.setTextSlotFrame(slotID, to: frame) }
        )
        if !isCompact {
            interactions.typingSlotID = editor.typing?.slotID
            interactions.textEditor = { slot, size, renderHeight in
                AnyView(PageTextEditor(editor: editor, style: book.style, slot: slot, size: size, renderHeight: renderHeight))
            }
        }
        return interactions
    }

    // MARK: Split layout (macOS / iPad regular)

    private var splitBrowser: some View {
        splitView
        .navigationTitle(book.title)
        #if os(macOS)
        .inspector(isPresented: Binding(get: { sidePanel != nil }, set: { shows in
            guard !shows else { return }
            if sidePanel == .format { closeFormat() }
            showTray = false
        })) {
            sidePanelView
                .inspectorColumnWidth(min: 248, ideal: 264)
        }
        #else
        // Never presented (the tray is a panel in the detail on iOS), but
        // without an inspector the split view rebuilt after unfolding the
        // iPhone Duo came back without its sidebar (UI test: 5 of 5 runs
        // failed without it, 2 of 2 passed with it).
        .inspector(isPresented: .constant(false)) { EmptyView() }
        #endif
        // The export flow covers the editor, but on iOS 26+ the toolbar (a
        // vertical column on the iPhone Duo) stayed on top of it and live
        // despite the hidden navigation bar, so its items go away instead.
        .toolbar { if !exportModel.isFlowPresented { editingToolbar } }
        #if os(iOS)
        .toolbar {
            if !exportModel.isFlowPresented {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation {
                            sidebarVisibility = sidebarVisibility == .detailOnly ? .all : .detailOnly
                        }
                    } label: {
                        Label(String(localized: "Pages", bundle: .module), systemImage: "sidebar.left")
                    }
                    .accessibilityIdentifier("sidebar-toggle")
                }
            }
        }
        .sheet(isPresented: $showReorderSheet) {
            reorderSheet
        }
        #endif
    }

    private var trayView: some View {
        TrayView(unplacedPhotos: editor.unplacedPhotos,
                 imageStore: imageStore,
                 hasSelectedSlot: editor.selectedSlotID != nil,
                 isFolderSourced: editor.isFolderSourced,
                 onTapPhoto: { editor.assignFromTray($0) },
                 onAddIdentifiers: { ids in Task { await editor.addLibraryPhotos(fromIdentifiers: ids) } },
                 onAddFileURLs: { editor.addLibraryPhotos(fromFileURLs: $0) })
    }

    private var pageSidebar: some View {
        List(selection: pageSelection) {
            if let cover = book.pages.first, cover.role == .cover {
                Section(String(localized: "Cover", bundle: .module)) {
                    sidebarRow(0...0)
                        .tag(cover.id)
                }
            }
            Section(String(localized: "Pages", bundle: .module)) {
                ForEach(pageRows, id: \.id) { row in
                    sidebarRow(row.pages)
                        .tag(row.id)
                }
                .onMove(perform: moveRows)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 280)
    }

    /// iOS DocumentGroup already hosts the document in a navigation stack whose
    /// bar carries the close button, the rename (title) menu and our toolbar.
    /// The split view's own column bars stacked a second row under it — a
    /// duplicate "Untitled" title menu and close button, half hidden behind
    /// Reorder — so on iOS they are hidden and the sidebar toggle moves into
    /// the document's bar.
    @ViewBuilder private var splitView: some View {
        #if os(iOS)
        NavigationSplitView(columnVisibility: regularSidebarVisibility) {
            pageSidebar
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            // The tray is a panel inside the detail, not an inspector: on the
            // iPhone Duo's inner display (951 pt) the inspector found no room
            // for a third column and covered the spread as a dimmed overlay,
            // and hiding the sidebar to make room tripped a split view
            // layout assertion. A panel changes no split view columns.
            HStack(spacing: 0) {
                spreadDetail
                    .frame(maxWidth: .infinity)
                if sidePanel != nil && splitSettled {
                    Divider()
                    // Without animation: the page would change its size with
                    // the panel, and the halves of the cover come apart.
                    sidePanelView
                        .frame(width: sidePanel == .format ? 290 : 248)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        // The split view picks its layout when it is built: built with the
        // tray already open (the tray carried over by unfolding the iPhone
        // Duo) it put the sidebar over the spread. The panel joins once the
        // columns are in place. Built while the folded display's tray sheet
        // still closes, it does so even without the panel, so it is built
        // again once the sheet is gone.
        .id(splitBuild)
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            if showTray { splitBuild += 1 }
            splitSettled = true
        }
        .onDisappear { splitSettled = false }
        #else
        NavigationSplitView {
            pageSidebar
        } detail: {
            spreadDetail
        }
        #endif
    }

    /// The page list after the cover: a two-page photo is one row.
    private var pageRows: [(id: UUID, pages: ClosedRange<Int>)] {
        SpreadPairing.listRows(for: book.pages).map { (book.pages[$0.lowerBound].id, $0) }
    }

    private func moveRows(from source: IndexSet, to destination: Int) {
        let move = SpreadPairing.pageMove(ofRows: source, to: destination, in: SpreadPairing.listRows(for: book.pages))
        editor.movePages(fromStandardOffsets: move.source, toStandardOffset: move.destination)
    }

    private func rowTitle(_ pages: ClosedRange<Int>) -> Text {
        pages.count == 1 ? Text("Page \(pages.lowerBound)", bundle: .module)
            : Text("Page \(pages.lowerBound)–\(pages.upperBound)", bundle: .module)
    }

    /// Both pages of the two-page photo a page belongs to; empty for any other page.
    private func pairedPages(of pageID: UUID?) -> [Page] {
        guard let spreadID = book.pages.first(where: { $0.id == pageID })?.spreadID else { return [] }
        return book.pages.filter { $0.spreadID == spreadID }
    }

    private var standardPages: [Page] {
        let coverCount = (book.pages.first?.role == .cover) ? 1 : 0
        return Array(book.pages.dropFirst(coverCount))
    }

    /// A page's sidebar thumbnail. First-class spread halves render as a
    /// folded open-book (both pages joined at a center spine fold) so the row
    /// reads as a two-page spread; standalone pages render as a single page.
    @ViewBuilder
    private func pageThumbnail(_ page: Page) -> some View {
        let pair = pairedPages(of: page.id)
        if pair.count == 2 {
            HStack(spacing: 0) {
                ForEach(pair) { half in
                    PageView(page: half, book: book, preset: editor.preset,
                             imageStore: imageStore, highlightedSlotID: nil)
                }
            }
            .overlay(alignment: .center) {
                Rectangle().fill(.black.opacity(0.18)).frame(width: 1)  // spine fold
            }
        } else {
            PageView(page: page, book: book, preset: editor.preset, imageStore: imageStore,
                     highlightedSlotID: nil)
        }
    }

    private func sidebarRow(_ indexes: ClosedRange<Int>) -> some View {
        let index = indexes.lowerBound, page = book.pages[index], pages = book.pages[indexes]
        return HStack(spacing: 10) {
            pageThumbnail(page)
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator, lineWidth: 0.5))
                .overlay(alignment: .topLeading) {
                    if pages.contains(where: \.isLocked) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.white)
                            .padding(2)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if pages.contains(where: { editor.pagesNeedingReview.contains($0.id) }) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .orange)
                            .padding(2)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                if page.role == .cover {
                    Text("Cover", bundle: .module)
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                } else {
                    rowTitle(indexes)
                        .font(.body.weight(.medium))
                }
                if pages.contains(where: { book.missingPhotoCount(on: $0) > 0 }) {
                    Label(String(localized: "Missing", bundle: .module), systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .labelStyle(.titleAndIcon)
                }
                if !editor.pageIndexesWithWarnings.isDisjoint(with: indexes) {
                    Label(String(localized: "Warning", bundle: .module), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .labelStyle(.titleAndIcon)
                        .accessibilityIdentifier("page-warning-badge-\(index)")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contextMenu {
            PageMenu(page: page, editor: editor) { templatePageTarget = $0 }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: "\(page.photoSlots.count)"))
        .accessibilityAddTraits(pages.contains { $0.id == editor.selectedPageID } ? .isSelected : [])
        .accessibilityIdentifier("page-thumbnail-\(index)")
    }

    // MARK: Detail: editable spread + template strip

    private var spreadDetail: some View {
        let pageIndex = editor.selectedPageID
            .flatMap { id in book.pages.firstIndex(where: { $0.id == id }) } ?? 0
        let spreads = SpreadPairing.spreads(for: book.pages)
        let spreadIndex = SpreadPairing.spreadIndex(for: book.pages, pageIndex: pageIndex)
        let spread = spreads.indices.contains(spreadIndex) ? spreads[spreadIndex] : spreads.last
        return VStack(spacing: 0) {
            // In this column, not over the split view: there it covered the sidebar.
            FontNotice(fonts: book.fontNames)
            if let spread {
                let isCoverSpread: Bool = spread.left == nil
                    && spread.right.map { book.pages[$0].role == .cover } == true
                // The cover spread's CoverSheetView also renders the back cover
                // (book.backCover) — a photo surface OUTSIDE book.pages[] — so its
                // banner must count that page too, or a missing back-cover photo
                // shows no warning while it's visible on screen.
                let bannerPages = [spread.left, spread.right].compactMap { $0.map { book.pages[$0] } }
                    + (isCoverSpread ? [book.backCover].compactMap { $0 } : [])
                missingBanner(pages: bannerPages)
                if isCoverSpread, let coverIdx = spread.right {
                    zoomableCanvas(pageCount: 2,
                                   extraWidthInches: editor.preset.spineBase
                                     + editor.preset.spinePerPage * Double(standardPages.count)) {
                        CoverSheetView(backPage: book.backCover,
                                       book: book, preset: editor.preset, imageStore: imageStore,
                                       interactions: editingInteractions,
                                       highlightedSlotID: editor.selectedSlotID ?? editor.selectedTextSlotID,
                                       replaceSourceSlotID: editor.replaceSourceSlotID,
                                       onEditTitle: { editor.beginSpineEditing() },
                                       editTitleHelp: Self.spineHelp) {
                            editablePage(at: coverIdx)
                        }
                    }
                } else {
                    // A first-class spread row renders its two member pages flush at
                    // the gutter (spacing: 0) so a panorama reads continuously across
                    // the seam. Normal facing pairs keep the standard gap (spacing: 8).
                    let isSpreadRow: Bool = spread.left.map { book.pages[$0].spreadID != nil } ?? false
                    zoomableCanvas(pageCount: 2) {
                        HStack(spacing: isSpreadRow ? 0 : 8) {
                            editablePage(at: spread.left)
                            editablePage(at: spread.right)
                        }
                        .overlay {
                            if spreadSeparatorVisible(left: spread.left, right: spread.right) {
                                Rectangle()
                                    .fill(Color.primary.opacity(0.3))
                                    .frame(width: 1)
                                    .allowsHitTesting(false)
                                    .accessibilityIdentifier("spread-separator")
                            }
                        }
                        // Container id: `.contain` first, or the slot ids inside vanish.
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("spread-canvas")
                    }
                }
                if editor.selectedPageID != nil && !editor.spreadTemplateOptions.isEmpty {
                    SpreadTemplateStripView(templates: editor.spreadTemplateOptions,
                                            pageAspect: editor.preset.trimSize.aspectRatio,
                                            onApply: { templateID in
                                                editor.applySpreadTemplate(templateID)
                                            })
                } else if editor.selectedPageID != nil
                            && !(editor.layoutOptionsByCount.isEmpty && editor.textLayoutOptions.isEmpty) {
                    TemplateStripView(groups: editor.layoutOptionsByCount,
                                      textLayouts: editor.textLayoutOptions,
                                      isTextLocked: editor.selectedPageHasLockedText,
                                      pageAspect: editor.preset.trimSize.aspectRatio,
                                      onApply: { count, candidate in
                                          editor.applyLayoutOption(count: count, candidate: candidate)
                                      },
                                      onApplyText: { editor.applyTextLayout($0) })
                }
            } else {
                Text("No pages", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        }
        .background {
            EditorCanvasBackground(mode: canvasBackgroundMode,
                                   customColor: Color(hex: canvasBackgroundHex))
                .ignoresSafeArea(edges: [.bottom, .leading, .trailing])
        }
        .snackbar(editor.isReplacing
            ? SnackbarConfig(message: String(localized: "Pick a photo from the tray to swap it in", bundle: .module),
                             actionTitle: String(localized: "Cancel", bundle: .module),
                             isPresented: Binding(get: { editor.isReplacing },
                                                  set: { show in if !show { editor.cancelReplace() } }),
                             action: { editor.cancelReplace() })
            : nil)
        #if os(macOS)
        // Window-level Escape: `.onExitCommand` only fires when the detail view
        // holds focus, but a tap-selected photo/text slot doesn't grant it, so
        // a hidden `.cancelAction` button catches Escape regardless of focus.
        // First Escape leaves replace mode; otherwise it clears the selection
        // so the photo/text actions popover + handles hide.
        .background {
            Button("") {
                // While typing, Escape ends that and leaves the box selected.
                if editor.isReplacing { editor.cancelReplace() }
                else if editor.typing != nil { editor.endTextEditing() }
                else { editor.deselectSlots() }
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        }
        // The zoom menu's own keys work only once the menu was opened.
        .background {
            Group {
                Button("") { zoomIn() }.keyboardShortcut("+", modifiers: .command)
                Button("") { zoomOut() }.keyboardShortcut("-", modifiers: .command)
                Button("") { zoomMode = .fitSpread }.keyboardShortcut("0", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .focusable()
        // The detail must remain focusable for Return/Delete shortcuts, but a
        // macOS resize can promote it to key focus and draw a giant blue ring
        // around the entire canvas. Selection chrome belongs on slots only.
        .focusEffectDisabled()
        .onKeyPress(.return) {
            if editor.typing == nil, let slotID = editor.selectedTextSlotID {
                editor.beginTextEditing(slotID)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.delete) {
            if editor.typing == nil, editor.selectedTextSlotID != nil {
                editor.removeSelectedTextSlot()
                return .handled
            }
            return .ignored
        }
        #endif
    }

    private func zoomableCanvas<Content: View>(pageCount: Int, extraWidthInches: Double = 0,
                                                @ViewBuilder content: @escaping () -> Content) -> some View {
        ZoomableEditorCanvas(mode: $zoomMode,
                             effectivePercentage: $effectiveZoomPercentage,
                             trimSize: editor.preset.trimSize,
                             pageCount: pageCount,
                             extraWidthInches: extraWidthInches,
                             onTapBackground: deselect,
                             content: content)
        .modifier(PhotoActionsInlineOverlay(editor: editor,
                                            slotIsLocked: editor.selectedSlotIsLocked,
                                            pageIsLocked: editor.selectedPageIsLocked))
        .modifier(TextActionsInlineOverlay(document: document, editor: editor, onFormat: toggleFormat))
    }

    /// While a photo is being replaced, a stray click changes nothing.
    private func deselect() {
        if !editor.isReplacing { editor.deselectSlots() }
    }

    @ViewBuilder
    private func editablePage(at index: Int?) -> some View {
        if let index, book.pages.indices.contains(index) {
            PageView(page: book.pages[index], book: book, preset: editor.preset,
                     imageStore: imageStore,
                     highlightedSlotID: editor.selectedSlotID ?? editor.selectedTextSlotID,
                     replaceSourceSlotID: editor.replaceSourceSlotID)
                .editing(editingInteractions)
                .pageMenu(book.pages[index], editor: editor) { templatePageTarget = $0 }
        } else {
            Color(white: 0.97)
                .aspectRatio(editor.preset.trimSize.aspectRatio, contentMode: .fit)
        }
    }

    /// Tooltip on the spine and the toolbar's rename item.
    private static var spineHelp: String {
        String(localized: "Edit the title printed on the spine \u{2014} text, font, size, and color",
               bundle: .module)
    }

    // MARK: Toolbar (shared by both layouts)

    @ToolbarContentBuilder
    private var editingToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Button {
                    editor.tryAnotherSelectedLayout()
                } label: {
                    Label(String(localized: "Try Another Layout", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!editor.canTryAnotherSelectedLayout)
                .accessibilityIdentifier("toolbar-reshuffle-page")

                Button {
                    editor.toggleSelectedPageLock()
                } label: {
                    Label(editor.selectedPageIsLocked
                              ? String(localized: "Unlock Page", bundle: .module)
                              : String(localized: "Lock Page", bundle: .module),
                          systemImage: editor.selectedPageIsLocked ? "lock.open" : "lock")
                }
                .disabled(editor.selectedPageID == nil)
                .accessibilityIdentifier("toolbar-lock-page")

                Divider()
                Button(String(localized: "Merge Facing Pages", bundle: .module), systemImage: "rectangle.split.2x1") {
                    editor.convertSelectedSpread()
                }
                .disabled(!editor.canConvertSelectedToSpread)
                .accessibilityIdentifier("spread-merge")

                Button(String(localized: "Split Spread", bundle: .module), systemImage: "rectangle.split.2x1.slash") {
                    editor.revertSelectedSpread()
                }
                .disabled(!editor.canRevertSelectedSpread)
                .accessibilityIdentifier("spread-split")

                Divider()
                Button(String(localized: "Add One Photo", bundle: .module), systemImage: "plus.rectangle") {
                    editor.increaseSelectedPageDensity()
                }
                .disabled(!editor.canIncreaseSelectedPageDensity)
                .accessibilityIdentifier("density-increase")

                Button(String(localized: "Remove One Photo", bundle: .module), systemImage: "minus.rectangle") {
                    editor.decreaseSelectedPageDensity()
                }
                .disabled(!editor.canDecreaseSelectedPageDensity)
                .accessibilityIdentifier("density-decrease")

                Divider()
                Toggle(String(localized: "Fit Photos and Text", bundle: .module), isOn: Binding(
                    get: { editor.selectedPageFitsText },
                    set: { editor.setSelectedPageFitsText($0) }
                ))
                .disabled(!editor.canFitSelectedPageText)
                .help(Text("Photos and text size follow the length of the text", bundle: .module))
                .accessibilityIdentifier("toolbar-fit-text")

                Button(String(localized: "Section Name…", bundle: .module), systemImage: "bookmark") {
                    sectionName = editor.selectedPageSectionName
                    showSectionName = true
                }
                .disabled(editor.selectedPageID == nil)
                .accessibilityIdentifier("toolbar-section-name")

                Picker(String(localized: "Photo Edges", bundle: .module), selection: Binding(
                    get: { editor.selectedPageEdgeStyle },
                    set: { editor.setSelectedPageEdgeStyle($0) }
                )) {
                    Text("Framed", bundle: .module).tag(EdgeStyle.framed)
                    Text("Tiled", bundle: .module).tag(EdgeStyle.tiled)
                    Text("Borderless", bundle: .module).tag(EdgeStyle.borderless)
                }
                .accessibilityIdentifier("toolbar-edge-style-page")

                ColorPicker(String(localized: "Page Background", bundle: .module), selection: Binding(
                    get: { Color(hex: editor.selectedPageEffectiveBackgroundHex) },
                    set: { editor.setSelectedPageBackground($0.rgbHexString) }
                ), supportsOpacity: false)
                .disabled(editor.selectedPageID == nil)
                .accessibilityIdentifier("page-bg-color")

                Button(String(localized: "Reset Page Style", bundle: .module), systemImage: "arrow.uturn.backward") {
                    editor.resetSelectedPageToDefault()
                }
                .disabled(editor.selectedPageID == nil)

                Button(String(localized: "Delete Page", bundle: .module), systemImage: "trash", role: .destructive) {
                    editor.deleteSelectedPage()
                }
                .disabled(!editor.canDeleteSelectedPage)
                .accessibilityIdentifier("toolbar-delete-page")
            } label: {
                Label(String(localized: "Page", bundle: .module), systemImage: "doc")
            }
            .help(Text("Layout and appearance for the selected page", bundle: .module))

            Menu {
                Button(String(localized: "Add Text", bundle: .module), systemImage: "textbox") {
                    editor.addTextSlotToSelectedPage()
                }
                .disabled(!editor.canAddTextToSelectedPage)
                .accessibilityIdentifier("toolbar-add-text")

                Button(String(localized: "Add Photo Note", bundle: .module), systemImage: "text.below.photo") {
                    editor.addNote(String(localized: "ABOVE Your text", bundle: .module))
                }
                .disabled(!editor.canAddTextToSelectedPage)
                .accessibilityIdentifier("toolbar-add-note")

                Button(String(localized: "Add Text Page", bundle: .module), systemImage: "doc.text") {
                    editor.addTextPage()
                }
                .disabled(editor.selectedPageID == nil)
                .accessibilityIdentifier("toolbar-add-text-page")

                Button(String(localized: "Continue Text on New Pages", bundle: .module), systemImage: "text.append") {
                    editor.continueSelectedPageText()
                }
                .disabled(!editor.canContinueSelectedPageText)
                .accessibilityIdentifier("toolbar-continue-text")

                Button(String(localized: "Add Chapter Title", bundle: .module), systemImage: "textformat.size.larger") {
                    editor.addChapterTitle(String(localized: "Chapter", bundle: .module))
                }
                .disabled(!editor.canAddChapterTitle)
                .accessibilityIdentifier("toolbar-add-chapter-title")

                Button(String(localized: "Add Contents Page", bundle: .module), systemImage: "list.number") {
                    editor.addContentsPage(title: String(localized: "Contents", bundle: .module))
                }
                .disabled(!editor.canAddContentsPage)
                .help(Text("Lists every chapter with its page number and keeps itself up to date", bundle: .module))
                .accessibilityIdentifier("toolbar-add-contents")

                Button(String(localized: "Place Remaining Photos", bundle: .module), systemImage: "rectangle.stack.badge.plus") {
                    editor.placeRemaining()
                }
                .disabled(editor.unplacedPhotoIDs.isEmpty)
                .accessibilityIdentifier("toolbar-place-remaining")
            } label: {
                Label(String(localized: "Add", bundle: .module), systemImage: "plus")
            }
            .help(Text("Add content to the book", bundle: .module))

            Menu {
                Button {
                    editor.beginSpineEditing()
                } label: {
                    Label(String(localized: "Rename Book\u{2026}", bundle: .module), systemImage: "character.cursor.ibeam")
                }
                .help(Self.spineHelp)
                .accessibilityIdentifier("toolbar-rename-book")

                Divider()
                Button(String(localized: "Rebuild Unlocked Pages", bundle: .module), systemImage: "shuffle") {
                    editor.reshuffleBook()
                }
                .accessibilityIdentifier("toolbar-reshuffle-book")

                Divider()
                ColorPicker(String(localized: "Book Background", bundle: .module), selection: Binding(
                    get: { Color(hex: editor.bookBackgroundHex) },
                    set: { editor.setBookBackground($0.rgbHexString) }
                ), supportsOpacity: false)
                .accessibilityIdentifier("book-bg-color")

                Button(String(localized: "Text Styles and Footer…", bundle: .module), systemImage: "textformat") {
                    showTextStyles = true
                }
                .accessibilityIdentifier("toolbar-text-styles")

                Picker(String(localized: "Default Photo Edges", bundle: .module), selection: Binding(
                    get: { editor.bookEdgeStyle },
                    set: { editor.setBookEdgeStyle($0) }
                )) {
                    Text("Framed", bundle: .module).tag(EdgeStyle.framed)
                    Text("Tiled", bundle: .module).tag(EdgeStyle.tiled)
                    Text("Borderless", bundle: .module).tag(EdgeStyle.borderless)
                }
                .accessibilityIdentifier("toolbar-edge-style-book")

                Picker(String(localized: "Photo Order", bundle: .module), selection: Binding(
                    get: { editor.bookPhotoOrder },
                    set: { editor.setBookPhotoOrder($0) }
                )) {
                    Text("Oldest First", bundle: .module).tag(PhotoOrder.oldestFirst)
                    Text("Newest First", bundle: .module).tag(PhotoOrder.newestFirst)
                }
                .accessibilityIdentifier("toolbar-photo-order-book")

                Divider()
                Button(String(localized: "Book Size and Format…", bundle: .module), systemImage: "aspectratio") {
                    showPresetPicker = true
                }
                .accessibilityIdentifier("toolbar-book-format")
                #if os(iOS)
                // Regular width: Reorder moved here so the sidebar toggle fits
                // the toolbar (a nine-item column on the iPhone Duo's inner
                // display) without pushing Export into the overflow menu.
                if horizontalSizeClass == .regular {
                    Button(String(localized: "Reorder Pages", bundle: .module), systemImage: "arrow.up.arrow.down") {
                        showReorderSheet = true
                    }
                    .accessibilityIdentifier("reorder-toggle")
                }
                if let openProfile {
                    Divider()
                    Button(String(localized: "Books and Purchases", bundle: .module), systemImage: "books.vertical") {
                        openProfile()
                    }
                    .help(Text("See how many books you have left, and buy more", bundle: .module))
                    .accessibilityIdentifier("toolbar-books-and-purchases")
                }
                #endif
            } label: {
                Label(String(localized: "Book", bundle: .module), systemImage: "book.closed")
            }
            .help(Text("Settings that affect the whole book", bundle: .module))
            .accessibilityIdentifier("toolbar-book-menu")

            #if os(macOS)
            Button(action: toggleFormat) {
                Label(String(localized: "Format", bundle: .module), systemImage: sidePanel == .format ? "paintbrush.fill" : "paintbrush")
            }
            .help(Text("Font, color, spacing and lists of this text", bundle: .module))
            .accessibilityIdentifier("format-toggle")
            #endif

            Button {
                // Behind the format panel the photos are out of sight.
                let shows = isCompact ? !showTray : sidePanel != .tray
                showTray = shows
                if shows { showFormat = false }
            } label: {
                Label(String(localized: "Photos", bundle: .module), systemImage: showTray ? "tray.full.fill" : "tray.full")
            }
            .help(showTray
                      ? Text("Hide unplaced photos", bundle: .module)
                      : Text("Show unplaced photos", bundle: .module))
            .accessibilityIdentifier("tray-toggle")

            Menu {
                canvasBackgroundChoice(String(localized: "White", bundle: .module), systemImage: "square.fill", mode: "white")
                canvasBackgroundChoice(String(localized: "Black", bundle: .module), systemImage: "square.fill", mode: "black")
                canvasBackgroundChoice(String(localized: "Transparent", bundle: .module), systemImage: "square.grid.3x3.square", mode: "clear")
                Divider()
                Button(String(localized: "Custom Color…", bundle: .module), systemImage: "paintpalette") {
                    showCanvasColorPicker = true
                }
            } label: {
                Label(String(localized: "Canvas", bundle: .module), systemImage: canvasBackgroundMode == "clear"
                      ? "square.grid.3x3.square" : "circle.lefthalf.filled")
            }
            .help(Text("Change the workspace color behind the book", bundle: .module))
            .accessibilityIdentifier("canvas-background-menu")
            .popover(isPresented: $showCanvasColorPicker, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Canvas Color", bundle: .module)
                        .font(.headline)
                    Text("This changes only the workspace behind the book.", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ColorPicker(String(localized: "Custom color", bundle: .module), selection: Binding(
                        get: { Color(hex: canvasBackgroundHex) },
                        set: { color in
                            canvasBackgroundHex = color.rgbHexString
                            canvasBackgroundMode = "custom"
                        }
                    ), supportsOpacity: false)
                    .accessibilityIdentifier("canvas-custom-color-picker")
                    HStack {
                        Spacer()
                        Button(String(localized: "Done", bundle: .module)) { showCanvasColorPicker = false }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(16)
                .frame(width: 280)
            }

            Menu {
                Button { zoomIn() } label: {
                    Label(String(localized: "Zoom In", bundle: .module), systemImage: "plus.magnifyingglass")
                }
                .keyboardShortcut("+", modifiers: .command)
                .accessibilityIdentifier("canvas-zoom-in")
                Button { zoomOut() } label: {
                    Label(String(localized: "Zoom Out", bundle: .module), systemImage: "minus.magnifyingglass")
                }
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityIdentifier("canvas-zoom-out")
                Divider()
                Button(String(localized: "Fit Spread", bundle: .module)) { zoomMode = .fitSpread }
                    .keyboardShortcut("0", modifiers: .command)
                ForEach(zoomSteps, id: \.self) { percent in
                    Button { zoomMode = .percentage(percent) } label: {
                        Text(verbatim: "\(percent)%")
                    }
                }
            } label: {
                Label {
                    Text("Zoom: \(zoomLabel)", bundle: .module)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "magnifyingglass")
                }
            }
            .help(Text("Choose a zoom level", bundle: .module))
            .accessibilityIdentifier("canvas-zoom-menu")

        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                exportModel.begin()
            } label: {
                Label(String(localized: "Export", bundle: .module), systemImage: "square.and.arrow.up")
            }
            .help(Text("Export or print your finished book", bundle: .module))
            .accessibilityIdentifier("toolbar-export")
        }
    }

    private func canvasBackgroundChoice(_ title: String, systemImage: String,
                                        mode: String) -> some View {
        Button {
            canvasBackgroundMode = mode
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                if canvasBackgroundMode == mode {
                    Spacer()
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private var zoomLabel: String {
        switch zoomMode {
        case .fitSpread: String(localized: "Fit", bundle: .module)
        case .percentage(let percent): "\(percent)%"
        }
    }

    private let zoomSteps = [10, 25, 50, 75, 100, 125, 150, 200, 400, 800]

    private func zoomIn() {
        let current = zoomMode.percentageValue.map(Double.init) ?? effectiveZoomPercentage
        zoomMode = .percentage(zoomSteps.first(where: { Double($0) > current + 0.01 }) ?? zoomSteps.last!)
    }

    private func zoomOut() {
        let current = zoomMode.percentageValue.map(Double.init) ?? effectiveZoomPercentage
        zoomMode = .percentage(zoomSteps.last(where: { Double($0) < current - 0.01 }) ?? zoomSteps.first!)
    }

    // MARK: Missing-photo banner (relink flow)

    @ViewBuilder
    private func missingBanner(pages: [Page]) -> some View {
        let missingCount = pages.reduce(0) { $0 + book.missingPhotoCount(on: $1) }
        if missingCount > 0 {
            HStack {
                Label(String(localized: "\(missingCount) photos are missing.", bundle: .module),
                      systemImage: "exclamationmark.triangle.fill")
                Spacer()
                Button(String(localized: "Relink…", bundle: .module)) { showRelinkSheet = true }
                    .help(Text("Find the missing photos or remove them from the book", bundle: .module))
                    .accessibilityIdentifier("relink-banner-button")
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.yellow.opacity(0.25), ignoresSafeAreaEdges: [])
            .background(.background, ignoresSafeAreaEdges: [])  // or the text lies on the canvas color
            .accessibilityIdentifier("missing-photos-banner")
        }
    }

    // MARK: Edge-style helpers

    private func edgeStyleLabel(_ style: EdgeStyle) -> String {
        switch style {
        case .framed: return String(localized: "Framed", bundle: .module)
        case .tiled: return String(localized: "Tiled", bundle: .module)
        case .borderless: return String(localized: "Borderless", bundle: .module)
        }
    }

    private func edgeStyleIcon(_ style: EdgeStyle) -> String {
        switch style {
        case .framed: return "rectangle.inset.filled"
        case .tiled: return "square.grid.2x2"
        case .borderless: return "rectangle.fill"
        }
    }

    // MARK: Compact layout (iPhone)

    #if os(iOS)
    struct ZoomTarget: Identifiable {
        let pages: ClosedRange<Int>
        var id: Int { pages.lowerBound }
    }

    // The tray sheet and the zoom cover belong to the compact layout only.
    // Unfolding an iPhone Duo (or widening an iPad window) swaps in the split
    // layout but left these modals up over it, so the tray covered the editor
    // instead of moving to the inspector. They present only while compact.
    // The tray state is shared with the inspector, so the dismissal that
    // follows a size-class change must not clear it; the zoom is compact-only
    // and is cleared when the width turns regular (see `body`).
    // Folding collapses the split view before the compact layout replaces
    // it, and the collapse reported `.detailOnly` back into this state, so
    // the split view rebuilt on unfolding came back without its sidebar.
    // Only regular-width changes (the user's sidebar toggle) are kept.
    private var regularSidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { sidebarVisibility },
                set: { if horizontalSizeClass == .regular { sidebarVisibility = $0 } })
    }

    private var compactTrayPresented: Binding<Bool> {
        let isCompact = horizontalSizeClass == .compact
        return Binding(get: { showTray && isCompact },
                       set: { if isCompact { showTray = $0 } })
    }

    private var compactZoomedPage: Binding<ZoomTarget?> {
        let isCompact = horizontalSizeClass == .compact
        return Binding(get: { isCompact ? zoomedPage : nil },
                       set: { zoomedPage = $0 })
    }

    private var compactRows: [(id: UUID, pages: ClosedRange<Int>)] {
        let cover = book.pages.first.flatMap { $0.role == .cover ? [($0.id, 0...0)] : nil } ?? []
        return cover + pageRows
    }

    private var compactBrowser: some View {
        // No NavigationStack of our own: iOS DocumentGroup already hosts the
        // document in one, and a nested stack stacked a second navigation bar
        // (duplicate title + back button) on top of the page list.
        Group {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 20) {
                        ForEach(compactRows, id: \.id) { row in
                            let index = row.pages.lowerBound, page = book.pages[index], pages = Array(book.pages[row.pages])
                            VStack(spacing: 6) {
                                // The cover row's CoverSheetView also renders the back
                                // cover (book.backCover, a photo surface outside pages[]),
                                // so its banner must include that page too.
                                missingBanner(pages: page.role == .cover
                                    ? [page] + [book.backCover].compactMap { $0 }
                                    : pages)
                                if page.role == .cover {
                                    CoverSheetView(backPage: book.backCover,
                                                   book: book, preset: editor.preset,
                                                   imageStore: imageStore,
                                                   interactions: editingInteractions,
                                                   highlightedSlotID: editor.selectedSlotID ?? editor.selectedTextSlotID,
                                                   replaceSourceSlotID: editor.replaceSourceSlotID,
                                                   onEditTitle: { editor.beginSpineEditing() },
                                                   editTitleHelp: Self.spineHelp) {
                                        PageView(page: page, book: book, preset: editor.preset,
                                                 imageStore: imageStore,
                                                 highlightedSlotID: editor.selectedSlotID ?? editor.selectedTextSlotID,
                                                 replaceSourceSlotID: editor.replaceSourceSlotID)
                                            .editing(editingInteractions)
                                            .pageMenu(page, editor: editor) { templatePageTarget = $0 }
                                    }
                                    // Fixed row height for the three-panel cover sheet in the
                                    // compact scroll; the sheet scales to fit within it.
                                    .frame(height: 200)
                                } else {
                                    HStack(spacing: 0) {
                                        ForEach(row.pages, id: \.self) { editablePage(at: $0) }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                    .shadow(radius: 2)
                                }
                                HStack(spacing: 12) {
                                    (page.role == .cover ? Text("Cover", bundle: .module) : rowTitle(row.pages))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if pages.contains(where: \.isLocked) {
                                        Image(systemName: "lock.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if pages.contains(where: { editor.pagesNeedingReview.contains($0.id) }) {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                    Button {
                                        editor.selectPage(page.id)
                                    } label: {
                                        Image(systemName: pages.contains { $0.id == editor.selectedPageID }
                                              ? "checkmark.circle.fill" : "circle")
                                            .font(.caption)
                                    }
                                    .accessibilityIdentifier("select-page-\(index)")
                                    Button {
                                        zoomedPage = ZoomTarget(pages: row.pages)
                                    } label: {
                                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                                            .font(.caption)
                                    }
                                    .accessibilityIdentifier("zoom-page-\(index)")
                                }
                            }
                            .id(page.id)
                        }
                    }
                    .padding()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: deselect)
                }
                .onChange(of: exportModel.isFlowPresented) { _, presented in
                    if !presented, let pageID = pageSelection.wrappedValue {
                        proxy.scrollTo(pageID, anchor: .center)
                    }
                }
            }
            .navigationTitle(book.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !exportModel.isFlowPresented { editingToolbar } }
            .toolbar {
                if !exportModel.isFlowPresented {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showReorderSheet = true
                        } label: {
                            Label(String(localized: "Reorder", bundle: .module), systemImage: "arrow.up.arrow.down")
                        }
                        .accessibilityIdentifier("reorder-toggle")
                    }
                }
            }
            .fullScreenCover(item: compactZoomedPage) { target in
                ZoomablePageView(pages: Array(book.pages[target.pages]), book: book,
                                 preset: editor.preset, imageStore: imageStore)
            }
            .sheet(isPresented: Binding(get: { isCompact && editor.typing != nil }, set: { if !$0 { editor.endTextEditing() } })) {
                TypingSheet(document: document, editor: editor)
            }
            .sheet(isPresented: Binding(get: { isCompact && showFormat && editor.typing == nil }, set: { if !$0 { showFormat = false } })) {
                FormatPanel(document: document, editor: editor, onClose: { showFormat = false })
                    .presentationDetents([.medium, .large])
                    // The page stays in view and in reach, to see what changes.
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(isPresented: compactTrayPresented) {
                TrayView(unplacedPhotos: editor.unplacedPhotos,
                         imageStore: imageStore,
                         hasSelectedSlot: editor.selectedSlotID != nil,
                         isFolderSourced: editor.isFolderSourced,
                         onTapPhoto: { editor.assignFromTray($0) },
                         onAddIdentifiers: { ids in Task { await editor.addLibraryPhotos(fromIdentifiers: ids) } },
                         onAddFileURLs: { editor.addLibraryPhotos(fromFileURLs: $0) })
                    .presentationDetents([.height(160), .medium])
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(160)))
            }
            .sheet(isPresented: $showReorderSheet) {
                reorderSheet
            }
            .snackbar(editor.isReplacing
                ? SnackbarConfig(message: String(localized: "Pick a photo from the tray to swap it in", bundle: .module),
                                 actionTitle: String(localized: "Cancel", bundle: .module),
                                 isPresented: Binding(get: { editor.isReplacing },
                                                      set: { show in if !show { editor.cancelReplace() } }),
                                 action: { editor.cancelReplace() })
                : nil)
            .modifier(PhotoActionsInlineOverlay(editor: editor,
                                                slotIsLocked: editor.selectedSlotIsLocked,
                                                pageIsLocked: editor.selectedPageIsLocked))
            .modifier(TextActionsInlineOverlay(document: document, editor: editor, onFormat: toggleFormat))
        }
    }

    private var reorderSheet: some View {
        NavigationStack {
            List {
                if let cover = book.pages.first, cover.role == .cover {
                    Section(String(localized: "Cover", bundle: .module)) {
                        Label(String(localized: "Cover stays first", bundle: .module), systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                }
                Section(String(localized: "Pages", bundle: .module)) {
                    ForEach(pageRows, id: \.id) { rowTitle($0.pages) }
                        .onMove(perform: moveRows)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(String(localized: "Reorder Pages", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { showReorderSheet = false }
                }
            }
        }
    }
    #endif
}

#if os(iOS)
/// Full-screen page with basic pinch zoom — carried from Plan 4 unchanged
/// (D14: zoom moved behind an explicit button; editing happens inline).
struct ZoomablePageView: View {
    /// One page, or both of a two-page photo.
    let pages: [Page]
    let book: Book
    let preset: PrintPreset
    let imageStore: any ImageStore

    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            HStack(spacing: 0) {
                ForEach(pages) { page in
                    PageView(page: page, book: book, preset: preset, imageStore: imageStore,
                             highlightedSlotID: nil)
                }
            }
                .scaleEffect(zoom * pinch)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in
                            state = value.magnification
                        }
                        .onEnded { value in
                            zoom = min(8, max(1, zoom * value.magnification))
                        }
                )
                .onTapGesture(count: 2) { zoom = 1 }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .accessibilityIdentifier("zoom-close")
            .padding()
        }
    }
}
#endif

/// Floating, NON-transient actions panel over the selected photo slot.
///
/// Rendered as an inline card (not a `.popover`) so it never captures the
/// pointer the way a transient macOS popover does — the page's move/resize
/// handles underneath stay draggable. Only the card itself is hit-testable;
/// the surrounding (empty) `GeometryReader` space passes clicks through to the
/// handles. `ActionsCardLayout` keeps the card inside the canvas. Selection is
/// sticky: it is no longer cleared by dismissing the panel (there is nothing
/// to dismiss) — tapping the photo again toggles it off.
private struct PhotoActionsInlineOverlay: ViewModifier {
    let editor: BookEditorModel
    let slotIsLocked: Bool
    let pageIsLocked: Bool

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(SelectedSlotBoundsKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor, editor.selectedSlotID != nil, !editor.isReplacing {
                    ActionsCardLayout(slot: proxy[anchor]) {
                        PhotoActionsPopover(editor: editor,
                                            slotIsLocked: slotIsLocked,
                                            pageIsLocked: pageIsLocked)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                            .shadow(radius: 8, y: 2)
                            // `.contain` first: a bare `accessibilityIdentifier` on a
                            // container OVERWRITES every descendant's identifier, which
                            // would erase the action buttons' own ids.
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("photo-actions-popover")
                    }
                }
            }
        }
    }
}
