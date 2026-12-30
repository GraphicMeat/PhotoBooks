import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The cover and facing pages of a design, one of each kind, with the user's
/// own photos: drawn live, so they match the book that comes out.
struct TemplateShowcase: View {
    let template: StarterTemplate
    let title: String
    let photos: [PhotoRef]
    let preset: PrintPreset
    let photoOrder: PhotoOrder
    let providers: AppProviders
    @State private var sample: (book: Book, openings: [[Page]])?
    @State private var imageStore: AppImageStore?

    private static let pageWidth: CGFloat = 160

    var body: some View {
        let size = CGSize(width: Self.pageWidth, height: Self.pageWidth / preset.trimSize.aspectRatio)
        VStack(alignment: .leading, spacing: 8) {
            Text("Pages in this design", bundle: .module).font(.headline)
            Text("Your photos, with sample text you can change later.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    if let sample, let imageStore {
                        ForEach(sample.openings, id: \.first?.id) { pages in
                            HStack(spacing: 0) {
                                ForEach(pages) { page in
                                    PageView(page: page, book: sample.book, preset: preset, imageStore: imageStore, highlightedSlotID: nil)
                                        .frame(width: size.width, height: size.height)
                                }
                            }
                            .overlay { Rectangle().stroke(Color.secondary.opacity(0.3), lineWidth: 1) }
                        }
                    }
                }
                .frame(height: size.height)
                .padding(2)
            }
            .id(template.id)      // a new design starts at its cover
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Pages in this design", bundle: .module))
            .accessibilityIdentifier("setup-design-pages")
        }
        .task(id: [template.id, photoOrder.rawValue]) {
            if imageStore == nil {
                let refs = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                imageStore = AppImageStore(fileSystemProvider: providers.fileSystem, photoKitProvider: providers.photoKit,
                                           refProvider: { refs })
            }
            sample = BookEngine().showcase(title: title, photos: photos, preset: preset, template: template, photoOrder: photoOrder,
                                           contentsTitle: String(localized: "Contents", bundle: .module))
        }
    }
}
