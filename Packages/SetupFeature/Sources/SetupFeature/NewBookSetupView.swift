import AppSupport
import CoreGraphics
import ModelLayer
import PhotoBookCore
import PhotoBookImport
import Photos
import PhotosUI   // PhotosPicker + PhotosPickerItem (available on iOS and macOS)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// New-document experience, three steps:
///   1. source — Apple Photos (permission → native `PhotosPicker` multi-select)
///      or a folder (file importer → all images auto-selected),
///   2. preset — cards from `PresetLibrary`, grouped by aspect class,
///   3. generate — `BookEngine.makeBook` off the main actor, then the
///      document is populated and `ContentView` switches to the browser.
public struct NewBookSetupView: View {
    @ObservedObject var document: BookDocument
    let providers: AppProviders
    /// Escapes the setup flow's first step back to `WelcomeView` (the
    /// `ContentView` owns the welcome/setup toggle this clears).
    var onExitToWelcome: () -> Void = {}
    /// Entered from the welcome screen's folder shortcut: open the folder
    /// panel immediately instead of showing the source cards first.
    var startInFolderPicker = false
    @Environment(\.undoManager) private var undoManager

    public init(document: BookDocument,
                providers: AppProviders,
                startInFolderPicker: Bool = false,
                onExitToWelcome: @escaping () -> Void = {}) {
        self.document = document
        self.providers = providers
        self.startInFolderPicker = startInFolderPicker
        self.onExitToWelcome = onExitToWelcome
    }

    enum Step {
        case source
        case permissionExplainer
        case subfolders
        case curation
        case bookShape
        case bookFormat
        case style
        case generating
    }

    @State private var step: Step = .source
    @State private var availablePhotos: [PhotoRef] = []
    @State private var selectedPhotoIDs: Set<PhotoID> = []
    @State private var bookTitle = String(localized: "My Book", bundle: .module)
    @State private var showFolderImporter = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotosPicker = false
    @State private var errorMessage: String?
    @State private var analyzeImportance = false
    @State private var activeProvider: (any PhotoProvider)?
    @State private var analysisDone = 0
    @State private var analysisTotal = 0
    @AppStorage(SizeUnit.key) private var sizeUnit = SizeUnit.regional
    @State private var selectedPreset: PrintPreset?
    @State private var selectedAspectClass: AspectClass?
    @State private var subfolderModel: SubfolderSelectionModel?
    @State private var pendingFolderRoot: URL?
    @State private var pendingFolderTitle = ""

    // MARK: Curation step

    @State private var curationModel = CurationStepModel()

    public var body: some View {
        VStack(spacing: 0) {
            switch step {
            case .source: sourceStep
            case .permissionExplainer:
                PermissionExplainerView(onUseFolder: {
                    step = .source
                    pickFolder()
                })
            case .subfolders: subfolderStep
            case .curation: curationStep
            case .bookShape: bookShapeStep
            case .bookFormat: bookFormatStep
            case .style: styleStep
            case .generating:
                ProgressView(analysisTotal > 0 && analysisDone < analysisTotal
                             ? String(localized: "Analyzing photos… (\(analysisDone)/\(analysisTotal))", bundle: .module)
                             : String(localized: "Laying out your book…", bundle: .module))
                    .padding(40)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.025))
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
        .nativeImporter(isPresented: $showFolderImporter,
                        prompt: String(localized: "Choose", bundle: .module),
                        message: String(localized: "Choose a folder of photos. Subfolders are included.", bundle: .module)) { url in
            handleFolderPick(.success(url))
        }
        .photosPicker(isPresented: $showPhotosPicker,
                      selection: $pickerItems,
                      maxSelectionCount: nil,
                      matching: .images,
                      photoLibrary: .shared())
        .onChange(of: pickerItems) { _, newItems in
            handlePickerSelection(newItems)
        }
        .onAppear { if startInFolderPicker { pickFolder() } }
        #if DEBUG
        .task { await loadScreenshotReviewFixtureIfRequested() }
        #endif
    }

    #if DEBUG
    /// Bypasses the file importer only for deterministic store captures. The
    /// normal setup flow remains unchanged; the screenshot runner supplies a
    /// temporary, permission-free folder through a launch argument.
    @MainActor
    private func loadScreenshotReviewFixtureIfRequested() async {
        guard step == .source,
              let path = UserDefaults.standard.string(forKey: "ScreenshotSetupFixtureFolder"),
              !path.isEmpty else { return }
        do {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let collection = try providers.fileSystem.makeCollection(fromFolder: url)
            let refs = try await providers.fileSystem.photoRefs(in: collection)
            guard !refs.isEmpty else { return }
            bookTitle = UserDefaults.standard.string(forKey: "ScreenshotBookTitle") ?? "Summer Stories"
            availablePhotos = refs
            selectedPhotoIDs = Set(refs.map(\.id))
            activeProvider = providers.fileSystem
            curationModel = defaultCurationModel(availableCount: refs.count)
            step = .curation
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    #endif

    /// Borderless chevron "Back" — the bare push-button looked clunky on macOS.
    private func backButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(String(localized: "Back", bundle: .module), systemImage: "chevron.backward")
        }
        .buttonStyle(.borderless)
        .help(Text("Go back to the previous step", bundle: .module))
        .accessibilityIdentifier("setup-back")
    }

    // MARK: Step 1 — source

    private var sourceStep: some View {
        VStack(spacing: 28) {
            setupHeader(step: 1,
                        title: String(localized: "Choose photos", bundle: .module),
                        subtitle: String(localized: "Start with Apple Photos or a folder on this device", bundle: .module)) {
                onExitToWelcome()
            }
            // Centered when it fits; scrolls on short displays (the iPhone
            // Duo's outer screen), where the stacked cards overflowed and
            // pushed the header under the navigation bar.
            ViewThatFits(in: .vertical) {
                VStack {
                    Spacer()
                    sourcePicker
                    Spacer()
                }
                ScrollView { sourcePicker }.roomForFocusRing()
            }
        }
        .padding(28)
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where are your photos?", bundle: .module)
                .font(.title2.bold())
            // Two fixed-width cards need 500pt; iPhone widths fall back
            // to the vertical stack.
            ViewThatFits {
                HStack(spacing: 20) { sourceCards }
                VStack(alignment: .leading, spacing: 20) { sourceCards }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var sourceCards: some View {
        Button {
            requestPhotosAccessThenPick()
        } label: {
            sourceCard(systemImage: "photo.on.rectangle.angled",
                       title: String(localized: "From Photos", bundle: .module),
                       subtitle: String(localized: "Albums from your Apple Photos library", bundle: .module))
        }
        .buttonStyle(.plain)
        .help(Text("Pick photos from your Apple Photos library", bundle: .module))
        .accessibilityIdentifier("source-photos")

        Button {
            pickFolder()
        } label: {
            sourceCard(systemImage: "folder",
                       title: String(localized: "From Folder", bundle: .module),
                       subtitle: String(localized: "JPEG, HEIC, PNG, TIFF, RAW", bundle: .module))
        }
        .buttonStyle(.plain)
        .help(Text("Pick photos from a folder of image files", bundle: .module))
        .accessibilityIdentifier("source-folder")
    }

    private func sourceCard(systemImage: String, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(height: 42)
            Text(title).font(.title3.bold())
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
            Spacer()
            HStack {
                Text("Choose source", bundle: .module).font(.caption.weight(.semibold))
                Spacer()
                Image(systemName: "arrow.right").font(.caption)
            }
            .foregroundStyle(Color.accentColor)
        }
        .padding(20)
        // Flexible frame: fixed 240×190 clipped subtitles on narrow iPhone
        // widths. Grow the height with content; keep a width band so the two
        // cards read well on macOS and ViewThatFits still falls back to the
        // vertical stack on iPhone (the ~500pt HStack won't fit).
        .frame(minWidth: 220, maxWidth: 260, minHeight: 190, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.18)) }
        .focusRingShape(.rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.05), radius: 12, y: 5)
    }

    private func requestPhotosAccessThenPick() {
        errorMessage = nil
        Task {
            // requestAccess() collapses the status to a Bool (true for full
            // AND limited), so it cannot drive the explainer split: re-read
            // the full status after the request and route through the tested
            // decision function. On access, present the native PhotosPicker.
            _ = await PhotoKitProvider.requestAccess()
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            switch photosAccessUI(for: status) {
            case .explainer:
                step = .permissionExplainer
            case .proceed, .proceedWithLimitedBanner:
                showPhotosPicker = true
            }
        }
    }

    /// Native picker → PHAsset pipeline. Maps the picker's ordered selection
    /// (via `itemIdentifier`, i.e. the PhotoKit local identifier) to PhotoRefs
    /// and jumps straight to curation.
    private func handlePickerSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        let identifiers = items.compactMap(\.itemIdentifier)
        pickerItems = []   // consume; re-picking starts fresh
        errorMessage = nil
        Task {
            do {
                let refs = try await providers.photoKit.photoRefs(forIdentifiers: identifiers)
                guard !refs.isEmpty else {
                    errorMessage = String(localized: "Couldn't read the selected photos.", bundle: .module)
                    return
                }
                availablePhotos = refs
                selectedPhotoIDs = Set(refs.map(\.id))
                activeProvider = providers.photoKit
                curationModel = defaultCurationModel(availableCount: refs.count)
                step = .curation
            } catch {
                errorMessage = String(localized: "Could not load the selected photos: \(error.localizedDescription)", bundle: .module)
            }
        }
    }

    private func pickFolder() {
        showFolderImporter = true
    }

    private func handleFolderPick(_ result: Result<URL, any Error>) {
        errorMessage = nil
        switch result {
        case .failure:
            return   // user cancelled
        case .success(let url):
            Task {
                do {
                    let collection = try providers.fileSystem.makeCollection(fromFolder: url)
                    let folders = try await providers.fileSystem.scanFolders(at: url)
                    guard !folders.isEmpty else {
                        errorMessage = String(localized: "No importable images found in \"\(collection.title)\".", bundle: .module)
                        return
                    }
                    if folders.count == 1 {
                        // Single folder (root-only or one subfolder): no
                        // choice to make — import straight away.
                        importFolders(folders.map(\.url), root: url, title: collection.title)
                    } else {
                        pendingFolderRoot = url
                        pendingFolderTitle = collection.title
                        subfolderModel = SubfolderSelectionModel(folders: folders)
                        step = .subfolders
                    }
                } catch {
                    errorMessage = String(localized: "Could not read that folder: \(error.localizedDescription)", bundle: .module)
                }
            }
        }
    }

    // MARK: Step 1b — subfolders

    /// Inline folder/photo selection after picking a folder that contains
    /// subfolders with images. Part of the "choose photos" step, so it
    /// keeps the step-1 chrome; Back returns to the source cards.
    @ViewBuilder private var subfolderStep: some View {
        if let subfolderModel, let pendingFolderRoot {
            VStack(spacing: 0) {
                setupHeader(step: 1,
                            title: String(localized: "Choose folders", bundle: .module),
                            subtitle: String(localized: "Pick which folders from “\(pendingFolderTitle)” to include", bundle: .module)) {
                    step = .source
                    self.subfolderModel = nil
                    self.pendingFolderRoot = nil
                }
                .padding([.horizontal, .top], 28)

                SubfolderPickerView(
                    model: subfolderModel,
                    rootTitle: pendingFolderTitle,
                    rootURL: pendingFolderRoot,
                    provider: providers.fileSystem,
                    onImport: { urls, excluded in
                        self.subfolderModel = nil
                        importFolders(urls, root: pendingFolderRoot,
                                      title: pendingFolderTitle, excluding: excluded,
                                      asChapters: subfolderModel.foldersAreChapters)
                        self.pendingFolderRoot = nil
                    }
                )
            }
        }
    }

    /// Loads refs from the chosen folders and enters the wizard's curation
    /// step — shared by the no-subfolders fast path and the sheet's Import.
    /// `excluding` carries per-photo deselections made in the sheet's
    /// preview grid.
    private func importFolders(_ urls: [URL], root: URL, title: String,
                               excluding excluded: Set<PhotoID> = [], asChapters: Bool = false) {
        errorMessage = nil
        Task {
            do {
                let refs = try await providers.fileSystem.photoRefs(inFolders: urls, root: root, asChapters: asChapters)
                    .filter { !excluded.contains($0.id) }
                guard !refs.isEmpty else {
                    errorMessage = String(localized: "No importable images found in \"\(title)\".", bundle: .module)
                    return
                }
                bookTitle = title
                availablePhotos = refs
                selectedPhotoIDs = Set(refs.map(\.id))   // folder: all auto-selected
                activeProvider = providers.fileSystem
                curationModel = defaultCurationModel(availableCount: refs.count)
                step = .curation
            } catch {
                errorMessage = String(localized: "Could not read that folder: \(error.localizedDescription)", bundle: .module)
            }
        }
    }

    // MARK: Step 1c — curation

    private func defaultCurationModel(availableCount: Int) -> CurationStepModel {
        let model = CurationStepModel(availableCount: availableCount)
        model.unit = .pages
        model.targetValue = 36
        return model
    }

    private var curationStep: some View {
        VStack(spacing: 16) {
            setupHeader(step: 2, title: String(localized: "Refine your selection", bundle: .module),
                        subtitle: String(localized: "Keep every photo or let us build a balanced story", bundle: .module)) {
                step = .source
            }
            CurationStepView(
                model: curationModel,
                photos: availablePhotos.filter { selectedPhotoIDs.contains($0.id) },
                provider: activeProvider ?? providers.photoKit,
                onUseAll: { step = .bookShape },
                onContinue: { analyzed, picked in
                    availablePhotos = analyzed
                    selectedPhotoIDs = picked
                    step = .bookShape
                }
            )
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Step 2 — preset

    @State private var edgeStyleDefault: EdgeStyle = .framed
    @State private var photoOrder: PhotoOrder = .oldestFirst
    @State private var template: StarterTemplate?
    /// Page color of a book without a design, which has its own.
    @State private var pageColorHex = BookStyle.standard.backgroundColorHex
    /// The pages of the design just picked, over the grid of designs.
    @State private var showsDesignPages = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showsAutomaticOptions = false

    private var bookShapeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            setupHeader(step: 3, title: String(localized: "Choose a book shape", bundle: .module),
                        subtitle: String(localized: "Start with the silhouette that best fits your photos", bundle: .module)) {
                step = .curation
            }
            // ScrollView (not Spacer-padded) so three tall cards can't squeeze
            // the Continue bar off a short iPhone screen — matches the format
            // and style steps below.
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 16) {
                    ForEach([AspectClass.landscape, .square, .portrait], id: \.rawValue) { aspect in
                        Button {
                            selectedAspectClass = aspect
                            if selectedPreset?.aspectClass != aspect { selectedPreset = nil }
                        } label: {
                            BookShapeCard(aspectClass: aspect,
                                          isSelected: selectedAspectClass == aspect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("setup-shape-\(aspect.rawValue)")
                    }
                }
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .roomForFocusRing()
            HStack {
                Text(selectedAspectClass?.displayTitle ?? String(localized: "Select a shape to continue", bundle: .module))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Continue", bundle: .module)) { step = .bookFormat }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(selectedAspectClass == nil)
                    .accessibilityIdentifier("setup-shape-continue")
            }
        }
        .padding(28)
    }

    /// A size the user typed reads in the unit they typed it in.
    private func name(of preset: PrintPreset) -> String {
        preset.isCustom ? sizeUnit.label(preset.trimSize) : preset.displayName
    }

    private var bookFormatStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            setupHeader(step: 4, title: String(localized: "Choose a book size", bundle: .module),
                        subtitle: String(localized: "Now choose the physical scale of your \(String(localized: "book", bundle: .module))", bundle: .module)) {
                step = .bookShape
            }
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 190), spacing: 14)],
                    alignment: .leading,
                    spacing: 14
                ) {
                    // First, as cards further down may be out of sight.
                    CustomSizeCard(current: selectedPreset?.isCustom == true ? selectedPreset : nil) {
                        selectedPreset = $0
                        selectedAspectClass = $0.aspectClass
                        // The sheet's button already said yes to the size.
                        step = .style
                    }
                    ForEach(PresetLibrary.all().filter { $0.aspectClass == selectedAspectClass }) { preset in
                        Button {
                            selectedPreset = preset
                        } label: {
                            PresetCard(preset: preset, isCurrent: selectedPreset?.id == preset.id)
                        }
                        .buttonStyle(.plain)
                        .help(Text("Choose this book size", bundle: .module))
                        .accessibilityValue(selectedPreset?.id == preset.id
                                            ? Text("Selected", bundle: .module)
                                            : Text("Not selected", bundle: .module))
                        .accessibilityIdentifier("preset-\(preset.id)")
                    }
                }
                .padding(.bottom, 12)
            }
            .roomForFocusRing()
            HStack {
                if let selectedPreset {
                    Text("\(name(of: selectedPreset)) selected", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Select a format to continue", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(String(localized: "Continue", bundle: .module)) {
                    step = .style
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedPreset == nil)
                .accessibilityIdentifier("setup-format-continue")
            }
        }
        .padding(28)
    }

    private var styleStep: some View {
        ZStack {
            // Stays below, so it keeps its place and kind of design.
            designGrid
                .opacity(showsDesignPages ? 0 : 1)
                .disabled(showsDesignPages)
                .accessibilityHidden(showsDesignPages)
            if showsDesignPages, let template, let selectedPreset {
                VStack(alignment: .leading, spacing: 16) {
                    setupHeader(step: 5, title: template.name,
                                // A phone needs the room for the pages.
                                subtitle: horizontalSizeClass == .compact ? ""
                                    : String(localized: "Your photos, with sample text you can change later.", bundle: .module)) {
                        showsDesignPages = false
                    }
                    TemplateShowcase(template: template, title: bookTitle,
                                     photos: availablePhotos.filter { selectedPhotoIDs.contains($0.id) },
                                     preset: selectedPreset, photoOrder: photoOrder, providers: providers)
                    createBar
                }
                .padding(28)
            }
        }
        .sheet(isPresented: $showsAutomaticOptions) { automaticOptions }
    }

    private var designGrid: some View {
        VStack(alignment: .leading, spacing: 16) {
            setupHeader(step: 5, title: String(localized: "Choose a book design", bundle: .module),
                        subtitle: String(localized: "Let your photos shape the pages, or start from a finished design with sample text.", bundle: .module)) {
                step = .bookFormat
            }
            TemplatePicker(selection: $template, automaticColorHex: pageColorHex, photoOrder: $photoOrder) {
                if template == nil { showsAutomaticOptions = true } else { showsDesignPages = true }
            }
            createBar
        }
        .padding(28)
    }

    private var createBar: some View {
        HStack {
            if let selectedPreset {
                Text("\(name(of: selectedPreset)) · \(template?.name ?? edgeStyleDefault.title)", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(String(localized: "Create my book", bundle: .module)) {
                if let selectedPreset { generate(with: selectedPreset) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            // Keep the primary action on one line; the summary beside it
            // wraps instead (it broke in two on the iPhone Duo's outer
            // display).
            .fixedSize()
            .disabled(selectedPreset == nil)
            .accessibilityIdentifier("setup-create-book")
        }
    }

    private var automaticOptions: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    pageColorPicker
                    standoutSpacingPicker
                    edgeStylePicker
                        .help(Text("Framed: photos sit inside a page margin with gaps. Tiled: photos fill to the page edge but keep gaps between them. Borderless: photos tile edge-to-edge with no gaps.", bundle: .module))
                        .accessibilityIdentifier("setup-edge-style-picker")
                }
                .padding()
            }
            .navigationTitle(Text("Automatic", bundle: .module))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()  // Done closes the sheet; the document adds a "<" that looks like leaving the book
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { showsAutomaticOptions = false }
                        .accessibilityIdentifier("setup-automatic-done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 760, minHeight: 420, idealHeight: 660)
        #endif
    }

    private var pageColorPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Page Background", bundle: .module).font(.headline)
            HStack(spacing: 12) {
                pageColorButton(Text("White", bundle: .module), hex: "#FFFFFF")
                pageColorButton(Text("Black", bundle: .module), hex: "#000000")
            }
            ColorPicker(String(localized: "Custom color", bundle: .module), selection: Binding(
                get: { Color(hex: pageColorHex) },
                set: { pageColorHex = $0.rgbHexString }
            ), supportsOpacity: false)
            .fixedSize()
            .accessibilityIdentifier("setup-page-color-custom")
        }
    }

    private func pageColorButton(_ name: Text, hex: String) -> some View {
        let isSelected = pageColorHex == hex
        return Button { pageColorHex = hex } label: {
            HStack {
                Circle().fill(Color(hex: hex)).stroke(.gray, lineWidth: 1).frame(width: 22, height: 22)
                name
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(.capsule)
            .focusRingShape(.capsule)
            .overlay { Capsule().stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("setup-page-color-\(hex.dropFirst())")
    }

    /// Book-wide edge style shown as miniature pages, so the spacing choice is
    /// understandable before the book is generated.
    private var edgeStylePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Photo edges", bundle: .module).font(.headline)
            Text("Choose how photos meet each other and the edge of the page.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(EdgeStyle.allCases, id: \.rawValue) { style in
                    Button {
                        edgeStyleDefault = style
                    } label: {
                        EdgeStyleCard(style: style, isSelected: edgeStyleDefault == style)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(style.title)
                    .accessibilityValue(edgeStyleDefault == style
                                        ? Text("Selected", bundle: .module)
                                        : Text("Not selected", bundle: .module))
                }
            }
        }
    }

    private var standoutSpacingPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Photo emphasis", bundle: .module).font(.headline)
            Text("Choose an even rhythm or let the strongest moments lead.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                Button { analyzeImportance = false } label: {
                    EmphasisCard(emphasized: false, isSelected: !analyzeImportance)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Balanced pages", bundle: .module))
                .accessibilityValue(!analyzeImportance
                                    ? Text("Selected", bundle: .module)
                                    : Text("Not selected", bundle: .module))

                Button { analyzeImportance = true } label: {
                    EmphasisCard(emphasized: true, isSelected: analyzeImportance)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Give standout photos more space", bundle: .module))
                .accessibilityValue(analyzeImportance
                                    ? Text("Selected", bundle: .module)
                                    : Text("Not selected", bundle: .module))
                .accessibilityIdentifier("setup-smart-spacing-toggle")
            }
        }
    }

    // MARK: Step 3 — generate

    private func generate(with preset: PrintPreset) {
        step = .generating
        var selected = availablePhotos.filter { selectedPhotoIDs.contains($0.id) }
        // Keep the complete curated pool attached to the document. Only the
        // selected subset is laid out below; photos left out by curation stay
        // unplaced so they remain visible in the editor tray and can replace
        // any placed photo later.
        let unselected = availablePhotos.filter { !selectedPhotoIDs.contains($0.id) }
        // Toggle OFF must mean no importance-weighted layout even when the
        // curation step already stamped `importance` as a side effect (the
        // engine honors it unconditionally). Strip it; keep `salientCenter`
        // — that feeds gutter-safe cropping, not layout weight.
        if !analyzeImportance {
            for i in selected.indices { selected[i].importance = nil }
        }
        let title = bookTitle
        var style = BookStyle.standard
        style.edgeStyle = edgeStyleDefault
        style.photoOrder = photoOrder
        style.backgroundColorHex = pageColorHex
        let chosenStyle = style
        // The curation step already ran this same Vision pre-pass (its refs
        // come back importance-stamped); re-running it here would double the
        // wait for no benefit, so only analyze when something is unstamped.
        let alreadyAnalyzed = !selected.isEmpty && selected.allSatisfy { $0.importance != nil }
        let template = template
        let shouldAnalyze = analyzeImportance && template == nil && !alreadyAnalyzed
        let provider = activeProvider
        Task {
            // Optional impure pre-pass: stamp content-importance onto the refs
            // so the (pure) engine can give important photos more room.
            var photos = selected
            // activeProvider is always set before the preset step is reachable
            // (in handlePickerSelection(_:) and handleFolderPick(_:)), so the nil branch
            // here is unreachable; assert in debug to catch a future regression
            // that would otherwise silently skip the opted-in analysis.
            assert(!shouldAnalyze || provider != nil,
                   "smart spacing on but no activeProvider — generate reached without a source")
            if shouldAnalyze, let provider {
                analysisTotal = selected.count
                analysisDone = 0
                photos = await ImageContentAnalyzer.analyze(
                    selected, provider: provider,
                    // total always echoes selected.count (set above); only the
                    // running `done` count needs to flow back to the UI.
                    progress: { done, _ in
                        Task { @MainActor in analysisDone = done }
                    })
            }
            // Immutable snapshot for safe capture in the @Sendable detached task.
            let stamped = photos
            // The engine itself is pure and deterministic; randomness (the
            // seed) lives here in the app layer, per the contract.
            let seed = UInt64.random(in: .min ... .max)
            let contentsTitle = String(localized: "Contents", bundle: .module)
            let book = await Task.detached(priority: .userInitiated) {
                var generated = template.map {
                    BookEngine().makeBook(title: title, photos: stamped, preset: preset, template: $0,
                                          photoOrder: chosenStyle.photoOrder, seed: seed, contentsTitle: contentsTitle)
                } ?? BookEngine().makeBook(title: title, photos: stamped, preset: preset,
                                           style: chosenStyle, seed: seed,
                                           contentsTitle: contentsTitle)
                generated.photoLibrary.append(contentsOf: unselected)
                return generated
            }.value
            document.create(book, undoManager: undoManager)
            // ContentView observes the document: pages are no longer empty,
            // so the setup flow is dismissed in favor of the browser.
        }
    }

    // MARK: - Shared setup chrome

    private func setupHeader(step number: Int, title: String, subtitle: String,
                             onBack: @escaping () -> Void) -> some View {
        let progress = HStack(spacing: 6) {
            ForEach(1...5, id: \.self) { index in
                Capsule()
                    .fill(index <= number ? Color.accentColor : Color.secondary.opacity(0.18))
                    .frame(width: index == number ? 28 : 10, height: 6)
            }
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                backButton(onBack)
                Spacer()
                Text("STEP \(number) OF 5", bundle: .module)
                    .font(.caption2.weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
            }
            // Wide: the progress dots sit beside a one-line title. Narrow
            // (iPhone, iPhone Duo folded): they move under it and the title
            // steps down a size rather than wrap to two large lines, leaving
            // the screen's choices room; only a title too long even then wraps.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom) {
                    headerText(title: title, subtitle: subtitle, font: .largeTitle.bold())
                    Spacer(minLength: 16)
                    progress
                }
                VStack(alignment: .leading, spacing: 10) {
                    headerText(title: title, subtitle: subtitle, font: .largeTitle.bold())
                    progress
                }
                VStack(alignment: .leading, spacing: 10) {
                    headerText(title: title, subtitle: subtitle, font: .title.bold())
                    progress
                }
                VStack(alignment: .leading, spacing: 10) {
                    headerText(title: title, subtitle: subtitle, font: .title.bold(), wraps: true)
                    progress
                }
            }
            Divider()
        }
    }

    private func headerText(title: String, subtitle: String, font: Font,
                            wraps: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(font)
                .fixedSize(horizontal: !wraps, vertical: true)
                .accessibilityIdentifier("setup-title")
            if !subtitle.isEmpty {
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct BookShapeCard: View {
    let aspectClass: AspectClass
    let isSelected: Bool
    @State private var turnProgress = 0.0
    @State private var isHovered = false
    @State private var animationTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 12) {
            AnimatedBookPreview(aspectRatio: aspectClass.sampleAspectRatio,
                                turnProgress: turnProgress)
            .frame(height: 112)

            VStack(spacing: 3) {
                Text(aspectClass.displayTitle)
                    .font(.headline)
                Text(aspectClass.shapeExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 210)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .focusRingShape(.rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(isHovered ? 0.34 : 0.18),
                              lineWidth: isSelected ? 2 : 1)
        }
        .shadow(color: .black.opacity(isHovered ? 0.10 : 0), radius: 10, y: 5)
        .animation(.easeOut(duration: 0.2), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
            if hovering { playBookAnimation() }
            else { resetBookAnimation() }
        }
        .onDisappear { animationTask?.cancel() }
    }

    private func playBookAnimation() {
        animationTask?.cancel()
        turnProgress = 0
        animationTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            for page in 1...4 {
                withAnimation(.easeInOut(duration: 0.72)) { turnProgress = Double(page) }
                try? await Task.sleep(for: .milliseconds(820))
                guard !Task.isCancelled else { return }
            }
        }
    }

    private func resetBookAnimation() {
        animationTask?.cancel()
        animationTask = nil
        withAnimation(.easeOut(duration: 0.24)) { turnProgress = 0 }
    }
}

/// Not `private`: also used by `PresetPickerView`'s format-switch sheet.
extension AspectClass {
    var displayTitle: String {
        switch self {
        case .landscape: String(localized: "Landscape", bundle: .module)
        case .square: String(localized: "Square", bundle: .module)
        case .portrait: String(localized: "Portrait", bundle: .module)
        }
    }

    var sampleAspectRatio: Double {
        switch self {
        case .landscape: 1.42
        case .square: 1
        case .portrait: 0.72
        }
    }

    var shapeExplanation: String {
        switch self {
        case .landscape: String(localized: "Wide and cinematic", bundle: .module)
        case .square: String(localized: "Balanced and versatile", bundle: .module)
        case .portrait: String(localized: "Tall and editorial", bundle: .module)
        }
    }
}

private struct EmphasisCard: View {
    let emphasized: Bool
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.07))
                if emphasized {
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.82))
                            .frame(width: 44)
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 2).fill(Color.orange.opacity(0.65))
                            RoundedRectangle(cornerRadius: 2).fill(Color.indigo.opacity(0.58))
                        }
                    }
                    .padding(7)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(3)
                    }
                } else {
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(index == 1 ? Color.orange.opacity(0.65)
                                      : Color.accentColor.opacity(0.62))
                        }
                    }
                    .padding(7)
                }
            }
            .frame(width: 92, height: 68)

            VStack(alignment: .leading, spacing: 3) {
                Text(emphasized ? String(localized: "Emphasize standouts", bundle: .module) : String(localized: "Balanced pages", bundle: .module))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(emphasized
                     ? String(localized: "Strong photos get larger, quieter pages", bundle: .module)
                     : String(localized: "Photos share the page more evenly", bundle: .module))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .focusRingShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.18),
                        lineWidth: isSelected ? 2 : 1)
        }
    }
}

private struct EdgeStyleCard: View {
    let style: EdgeStyle
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            pagePreview
                .frame(height: 82)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.title).font(.subheadline.weight(.semibold))
                    Text(style.explanation)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .focusRingShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.18),
                        lineWidth: isSelected ? 2 : 1)
        }
    }

    private var pagePreview: some View {
        GeometryReader { proxy in
            let outer: CGFloat = style.hasOuterMargin ? 8 : 0
            let gap: CGFloat = style.keepsGutter ? 4 : 0
            let width = max(0, proxy.size.width - outer * 2)
            let height = max(0, proxy.size.height - outer * 2)
            HStack(spacing: gap) {
                previewTile(color: Color.accentColor.opacity(0.78))
                    .frame(width: max(0, width * 0.57 - gap / 2))
                VStack(spacing: gap) {
                    previewTile(color: Color.orange.opacity(0.72))
                    previewTile(color: Color.indigo.opacity(0.66))
                }
                .frame(width: max(0, width * 0.43 - gap / 2))
            }
            .frame(width: width, height: height)
            .padding(outer)
            .background(Color.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .aspectRatio(1.55, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .shadow(color: .black.opacity(0.08), radius: 3, y: 2)
    }

    private func previewTile(color: Color) -> some View {
        Rectangle()
            .fill(LinearGradient(colors: [color, color.opacity(0.62)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

private extension EdgeStyle {
    var title: String {
        switch self {
        case .framed: String(localized: "Framed", bundle: .module)
        case .tiled: String(localized: "Tiled", bundle: .module)
        case .borderless: String(localized: "Borderless", bundle: .module)
        }
    }

    var explanation: String {
        switch self {
        case .framed: String(localized: "Margin and space between photos", bundle: .module)
        case .tiled: String(localized: "To the page edge, with space", bundle: .module)
        case .borderless: String(localized: "Edge-to-edge, without gaps", bundle: .module)
        }
    }
}

/// Thumbnail grid cell for the setup flow. Loads straight from the provider
/// (the book — and thus the `ImageStore` — does not exist yet).
struct ProviderThumbnailCell: View {
    let ref: PhotoRef
    let provider: any PhotoProvider
    let isSelected: Bool
    /// Square cells for uniform lazy grids (subfolder preview); false keeps
    /// the photo's natural aspect for masonry layouts (curation review).
    var square = false
    let toggle: () -> Void

    @State private var image: CGImage?

    var body: some View {
        Button(action: toggle) {
            ZStack(alignment: .bottomTrailing) {
                // A `.fill` image must live in an `.overlay` of a fixed-
                // aspect container: as a direct child it expands the cell
                // beyond the proposed size (visible in LazyVGrid, which
                // proposes column widths, unlike the masonry Layout's exact
                // frames).
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(square ? 1 : max(ref.aspectRatio, 0.2), contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Color(white: 0.85)
                        }
                    }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .saturation(isSelected ? 1 : 0.72)
                .opacity(isSelected ? 1 : 0.72)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .padding(8)
            }
            .focusRingShape(.rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
            }
        }
        .buttonStyle(.plain)
        .help(isSelected ? Text("Selected — click to remove from the book", bundle: .module)
                         : Text("Click to include this photo", bundle: .module))
        .task(id: ref.id) {
            image = try? await provider.thumbnail(for: ref, maxPixelSize: 192)
        }
    }
}
