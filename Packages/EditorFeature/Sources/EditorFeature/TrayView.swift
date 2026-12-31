import AppSupport
import CoreGraphics
import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The photo tray: every library photo not placed in any slot, in stable
/// library order. Presentational (D11): values + closures in. The browser
/// shows it as a trailing inspector (macOS/iPad) or a bottom sheet with
/// detents (iPhone — D14).
struct TrayView: View {
    let unplacedPhotos: [PhotoRef]
    let imageStore: any ImageStore
    let hasSelectedSlot: Bool
    /// When true the book's photos are folder-sourced, so "Add from Library"
    /// opens a file importer instead of the Photos picker.
    let isFolderSourced: Bool
    let onTapPhoto: @MainActor (PhotoID) -> Void
    /// Picked Photos-library identifiers (PhotoKit local IDs) to add.
    let onAddIdentifiers: @MainActor ([String]) -> Void
    /// Picked image file URLs to add (folder-sourced books).
    let onAddFileURLs: @MainActor ([URL]) -> Void

    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var pickerItems: [PhotosPickerItem] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Label(String(localized: "Available Photos", bundle: .module), systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                    Spacer()
                    Text("\(unplacedPhotos.count) available", bundle: .module)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                }
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    if isFolderSourced { showFileImporter = true } else { showPhotosPicker = true }
                } label: {
                    Label(String(localized: "Add from Library", bundle: .module), systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.top, 4)
                .help(Text("Bring more photos into the book from your library", bundle: .module))
                .accessibilityIdentifier("tray-add-from-library")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            Divider()
            photoGrid
        }
        // Contain first: an identifier on a plain container replaces the tiles' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photo-tray")
        .photosPicker(isPresented: $showPhotosPicker, selection: $pickerItems,
                      maxSelectionCount: nil, matching: .images, photoLibrary: .shared())
        .onChange(of: pickerItems) { _, items in
            let identifiers = items.compactMap(\.itemIdentifier)
            pickerItems = []   // consume; re-picking starts fresh
            if !identifiers.isEmpty { onAddIdentifiers(identifiers) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty { onAddFileURLs(urls) }
        }
    }

    /// Only the tiles on screen exist: a book can hold thousands of photos,
    /// and every tile decodes its photo from the original file.
    private var photoGrid: some View {
        GeometryReader { proxy in
            let grid = TrayColumns(aspectRatios: unplacedPhotos.map(\.aspectRatio),
                                   width: proxy.size.width - 2 * Self.gridPadding)
            ScrollView {
                HStack(alignment: .top, spacing: TrayColumns.spacing) {
                    ForEach(grid.columns.indices, id: \.self) { column in
                        LazyVStack(spacing: TrayColumns.spacing) {
                            ForEach(grid.columns[column].map { TrayItem(index: $0, photo: unplacedPhotos[$0]) }) { item in
                                tile(item.photo, index: item.index)
                                    .frame(height: grid.height(of: item.index))
                            }
                        }
                        .frame(width: grid.columnWidth)
                    }
                }
                .padding(Self.gridPadding)
            }
        }
    }

    private static let gridPadding: CGFloat = 12

    private func tile(_ photo: PhotoRef, index: Int) -> some View {
        Button {
            onTapPhoto(photo.id)
        } label: {
            TrayThumbnail(photoID: photo.id, imageStore: imageStore)
                .opacity(hasSelectedSlot ? 1 : 0.6)
                .focusRingShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!hasSelectedSlot)
        .help(hasSelectedSlot ? Text("Use this photo in the selected frame", bundle: .module)
                              : Text("Select a frame on the page first", bundle: .module))
        .accessibilityIdentifier("tray-item-\(index)")
    }

    private var hint: String {
        if unplacedPhotos.isEmpty {
            return String(localized: "All available photos are in the book. Add more from your library below.", bundle: .module)
        }
        if hasSelectedSlot {
            return String(localized: "Choose a photo to replace the selected image or fill its frame.", bundle: .module)
        }
        return String(localized: "These include photos left out of the original selection. Select a frame to use one.", bundle: .module)
    }
}

private struct TrayItem: Identifiable {
    let index: Int
    let photo: PhotoRef
    var id: PhotoID { photo.id }
}

struct TrayThumbnail: View {
    let photoID: PhotoID
    let imageStore: any ImageStore

    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color(white: 0.85)
            if let image = image ?? imageStore.cachedThumbnail(for: photoID, maxPixelSize: 256) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: photoID) {
            image = try? await imageStore.thumbnail(for: photoID, maxPixelSize: 256)
        }
        // Scrolled away: the size-limited cache keeps it, not the tile.
        .onDisappear { image = nil }
    }
}

/// Shortest-column masonry: which photo goes in which column. Worked out
/// from the aspect ratios alone, so no tile has to exist to be measured.
struct TrayColumns: Equatable {
    static let minimumColumnWidth: CGFloat = 82
    static let spacing: CGFloat = 8

    /// Indices into the photo list, top to bottom, for each column.
    let columns: [[Int]]
    let columnWidth: CGFloat
    private let aspectRatios: [CGFloat]

    init(aspectRatios: [Double], width proposed: CGFloat) {
        let width = proposed.isFinite && proposed > 0 ? proposed : Self.minimumColumnWidth
        let fitting = max(1, Int((width + Self.spacing) / (Self.minimumColumnWidth + Self.spacing)))
        // No more columns than photos.
        let count = min(max(1, aspectRatios.count), fitting)
        columnWidth = max(1, (width - CGFloat(count - 1) * Self.spacing) / CGFloat(count))
        self.aspectRatios = aspectRatios.map { $0.isFinite && $0 > 0 ? min(4, max(0.25, CGFloat($0))) : 1 }

        var columns = [[Int]](repeating: [], count: count)
        var heights = [CGFloat](repeating: 0, count: count)
        for (index, aspect) in self.aspectRatios.enumerated() {
            // The first of the shortest columns.
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[column].append(index)
            heights[column] += columnWidth / aspect + Self.spacing
        }
        self.columns = columns
    }

    func height(of index: Int) -> CGFloat { columnWidth / aspectRatios[index] }
}
