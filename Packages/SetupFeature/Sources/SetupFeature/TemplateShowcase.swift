import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The cover and facing pages of a design, one of each kind, to leaf through.
/// Drawn live with the user's own photos, so they match the book that comes out.
struct TemplateShowcase: View {
    let template: StarterTemplate
    let title: String
    let photos: [PhotoRef]
    let preset: PrintPreset
    let photoOrder: PhotoOrder
    let providers: AppProviders
    @Environment(\.dismiss) private var dismiss
    @State private var sample: (book: Book, openings: [[Page]], store: AppImageStore)?
    @State private var current: Int? = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                pages
                controls
                Text("Your photos, with sample text you can change later.", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                FontNotice(fonts: template.fonts, alwaysShowsLicense: true).clipShape(.rect(cornerRadius: 8))
            }
            .padding()
            .navigationTitle(Text(verbatim: template.name))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()  // Done closes the sheet; the document adds a "<" that looks like leaving the book
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { dismiss() }
                        .accessibilityIdentifier("setup-design-done")
                }
            }
        }
        #if os(macOS)
        // A sheet takes the smallest width, and a height that fits the window.
        .frame(minWidth: 760, minHeight: 420, idealHeight: 660)
        #endif
        .task {
            let refs = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let store = AppImageStore(fileSystemProvider: providers.fileSystem, photoKitProvider: providers.photoKit,
                                      refProvider: { refs })
            let (book, openings) = BookEngine().showcase(title: title, photos: photos, preset: preset, template: template, photoOrder: photoOrder,
                                                         contentsTitle: String(localized: "Contents", bundle: .module))
            sample = (book, openings, store)
        }
    }

    private var pages: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                if let sample {
                    ForEach(sample.openings.indices, id: \.self) { index in
                        let opening = sample.openings[index]
                        HStack(spacing: 0) {
                            ForEach(opening) { page in
                                PageView(page: page, book: sample.book, preset: preset, imageStore: sample.store, highlightedSlotID: nil)
                            }
                        }
                        .aspectRatio(preset.trimSize.aspectRatio * Double(opening.count), contentMode: .fit)
                        .overlay { Rectangle().stroke(Color.secondary.opacity(0.3), lineWidth: 1) }
                        // Behind the pages, or each text and photo casts a shadow of its own.
                        .background { Rectangle().fill(.white).shadow(color: .black.opacity(0.25), radius: 6, y: 2) }
                        .padding(12)
                        .containerRelativeFrame([.horizontal, .vertical])
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        .accessibilityIdentifier("setup-design-pages")
    }

    private var controls: some View {
        let index = current ?? 0, count = sample?.openings.count ?? 0
        return HStack {
            Button { turn(by: -1) } label: { Label(String(localized: "Back", bundle: .module), systemImage: "chevron.backward") }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .fixedSize()      // the word stays whole on a narrow phone
                .disabled(index == 0)
                .accessibilityIdentifier("setup-design-back")
            Spacer()
            (index == 0 ? Text("Cover", bundle: .module) : Text("\(index + 1) of \(count)", bundle: .module))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Button { turn(by: 1) } label: {
                Label(String(localized: "Next", bundle: .module), systemImage: "chevron.forward")
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .fixedSize()
            .disabled(index + 1 >= count)
            .accessibilityIdentifier("setup-design-next")
        }
        .lineLimit(1)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    /// Reads the page now: a keyboard shortcut can run an action from an earlier page.
    private func turn(by step: Int) {
        let last = (sample?.openings.count ?? 1) - 1
        withAnimation { current = min(max((current ?? 0) + step, 0), last) }
    }
}
