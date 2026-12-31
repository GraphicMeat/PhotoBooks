import AppSupport
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The cover and facing pages of a design, one of each kind, to leaf through:
/// one large, the others small beside it (below it on a phone), or all at once.
/// Drawn live with the user's own photos, so they match the book that comes out.
struct TemplateShowcase: View {
    let template: StarterTemplate
    let title: String
    let photos: [PhotoRef]
    let preset: PrintPreset
    let photoOrder: PhotoOrder
    let providers: AppProviders
    @State private var sample: (book: Book, openings: [[Page]], store: AppImageStore)?
    @State private var current: Int? = 0
    @State private var showsAll = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 12) {
                viewer
                fontNotice
            }
            // Too low for all of it: the pages take the height, and the notice
            // about the fonts shows its top and scrolls up.
            ScrollView {
                VStack(spacing: 12) {
                    viewer.containerRelativeFrame(.vertical) { height, _ in max(height - 40, 260) }
                    fontNotice
                }
            }
        }
        .frame(maxHeight: .infinity)
        .task {
            let refs = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let store = AppImageStore(fileSystemProvider: providers.fileSystem, photoKitProvider: providers.photoKit,
                                      refProvider: { refs })
            let (book, openings) = BookEngine().showcase(title: title, photos: photos, preset: preset, template: template, photoOrder: photoOrder,
                                                         contentsTitle: String(localized: "Contents", bundle: .module))
            sample = (book, openings, store)
        }
    }

    private var fontNotice: some View {
        FontNotice(fonts: template.fonts, alwaysShowsLicense: true).clipShape(.rect(cornerRadius: 8))
    }

    private var viewer: some View {
        let isCompact = horizontalSizeClass == .compact
        return VStack(spacing: 12) {
            HStack(spacing: 16) {
                if !isCompact, !showsAll {
                    // Its full length must not count as the height needed.
                    thumbnails(.vertical).frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity).frame(width: 148)
                }
                VStack(spacing: 12) {
                    pages
                        // Stays, so it keeps its place.
                        .opacity(showsAll ? 0 : 1)
                        .accessibilityHidden(showsAll)
                        .overlay { if showsAll { overview } }
                        // The overview needs as much as the pages with the row below
                        // them, or opening it would lay out the view anew.
                        .frame(minHeight: 0, idealHeight: isCompact && showsAll ? 288 : 220, maxHeight: .infinity)
                    ViewThatFits(in: .horizontal) {
                        controls
                        controls.labelStyle(.iconOnly)
                    }
                }
            }
            if isCompact, !showsAll { thumbnails(.horizontal).frame(height: 56) }
        }
    }

    private var pages: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(indices, id: \.self) { index in
                    opening(index)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("setup-design-opening-\(index)")
                        // Behind the pages, or each text and photo casts a shadow of its own.
                        .background { Rectangle().fill(.white).shadow(color: .black.opacity(0.25), radius: 6, y: 2) }
                        .padding(12)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        #if os(iOS)
        // Turning an iPhone leaves the page beside the current one on screen.
        // Only a changed position scrolls, so take it away and give it back.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { old, new in
            guard old > 0, old != new, let index = current else { return }
            Task {
                current = nil
                try? await Task.sleep(for: .milliseconds(50))
                current = index
            }
        }
        #endif
        .accessibilityIdentifier("setup-design-pages")
    }

    private var indices: Range<Int> { 0..<(sample?.openings.count ?? 0) }

    @ViewBuilder private func opening(_ index: Int) -> some View {
        if let sample {
            let opening = sample.openings[index]
            HStack(spacing: 0) {
                ForEach(opening) { page in
                    PageView(page: page, book: sample.book, preset: preset, imageStore: sample.store, highlightedSlotID: nil)
                }
            }
            .aspectRatio(preset.trimSize.aspectRatio * Double(opening.count), contentMode: .fit)
            .overlay { Rectangle().stroke(Color.secondary.opacity(0.3), lineWidth: 1) }
        }
    }

    // MARK: Small pages

    private func thumbnails(_ axis: Axis.Set) -> some View {
        ScrollViewReader { scroll in
            ScrollView(axis) {
                let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
                layout { ForEach(indices, id: \.self) { thumbnail($0) } }
                    .padding(4)
            }
            .onChange(of: current, initial: true) { _, index in withAnimation { scroll.scrollTo(index) } }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in scroll.scrollTo(current) }
        }
        .accessibilityIdentifier("setup-design-thumbnails")
    }

    private var overview: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: horizontalSizeClass == .compact ? 130 : 200, maximum: 300), spacing: 14)], spacing: 14) {
                ForEach(indices, id: \.self) { thumbnail($0) }
            }
            .padding(4)
        }
        .accessibilityIdentifier("setup-design-overview")
    }

    private func thumbnail(_ index: Int) -> some View {
        let isCurrent = index == current
        return Button {
            showsAll = false
            withAnimation { current = index }
        } label: {
            opening(index)
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(isCurrent ? Color.accentColor : .clear, lineWidth: 3) }
                .contentShape(.rect)
                .focusRingShape(.rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(position(index))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("setup-design-page-\(index)")
        .id(index)
    }

    // MARK: Controls

    private func position(_ index: Int) -> Text {
        index == 0 ? Text("Cover", bundle: .module) : Text("\(index + 1) of \(indices.count)", bundle: .module)
    }

    private var controls: some View {
        let index = current ?? 0
        return HStack {
            Button { turn(by: -1) } label: { Label(String(localized: "Previous", bundle: .module), systemImage: "chevron.backward") }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .fixedSize()      // the word stays whole on a narrow phone
                .disabled(index == 0 || showsAll)
                .accessibilityIdentifier("setup-design-back")
            Spacer()
            Button { withAnimation { showsAll.toggle() } } label: {
                Label { showsAll ? Text("All pages", bundle: .module) : position(index) } icon: { Image(systemName: "square.grid.2x2") }
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
            }
            .fixedSize()
            .help(Text("All pages", bundle: .module))
            .accessibilityAddTraits(showsAll ? .isSelected : [])
            .accessibilityIdentifier("setup-design-all")
            Spacer()
            Button { turn(by: 1) } label: {
                Label(String(localized: "Next", bundle: .module), systemImage: "chevron.forward")
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .fixedSize()
            .disabled(index + 1 >= indices.count || showsAll)
            .accessibilityIdentifier("setup-design-next")
        }
        .lineLimit(1)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    /// Reads the page now: a keyboard shortcut can run an action from an earlier page.
    private func turn(by step: Int) {
        withAnimation { current = min(max((current ?? 0) + step, 0), max(indices.count - 1, 0)) }
    }
}
