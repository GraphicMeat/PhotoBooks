import AppSupport
import ModelLayer
import PhotoBookCore
import SwiftUI
import UniformTypeIdentifiers

/// Editorial home for an empty document. The primary action starts the guided
/// creation flow; opening an existing project stays deliberately secondary.
struct WelcomeView: View {
    let onCreate: () -> Void
    /// Same flow, but straight to the folder panel — users looking for
    /// "import my photo folder" otherwise reach for "Open an existing book"
    /// and hit a project picker that rejects folders.
    let onCreateFromFolder: () -> Void
    /// Opens "Books and purchases".
    let onOpenProfile: () -> Void

    #if os(macOS)
    @Environment(\.openDocument) private var openDocument
    @State private var showOpenImporter = false
    @State private var errorMessage: String?
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        ZStack {
            Color.primary.opacity(0.035).ignoresSafeArea()
            #if os(macOS)
            sideBySide
            #else
            // Regular width (iPad, iPhone Duo inner display): the side-by-side
            // layout keeps "Create" on screen; the stacked column pushed it
            // below the fold. Scrolls only if the window is too short.
            GeometryReader { proxy in
                if horizontalSizeClass == .regular {
                    ScrollView {
                        sideBySide
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                } else {
                    // Compact: the artwork shrinks, then moves below the copy,
                    // so a short display (iPhone Duo folded, iPhone SE) still
                    // shows both ways to start a book without scrolling.
                    ViewThatFits(in: .vertical) {
                        compactStack(previewHeight: 260)
                        compactStack(previewHeight: 150)
                        ScrollView {
                            compactStack(previewHeight: 200, previewFirst: false)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 520)
        #endif
        #if os(macOS)
        // Native panel, not `fileImporter`: this one greys out every photo and
        // folder on screen, so it has to say why — `fileImporter` can set
        // neither prompt nor message.
        .nativeImporter(isPresented: $showOpenImporter,
                        contentTypes: [.photoBook],
                        prompt: String(localized: "Open Project", bundle: .module),
                        message: String(localized: "Choose a PhotoBooks project. To start from photos or a folder, go back and pick “Create a new book”.", bundle: .module)) { url in
            openProject(at: url)
        }
        #endif
    }

    #if os(iOS)
    private func compactStack(previewHeight: CGFloat, previewFirst: Bool = true) -> some View {
        VStack(spacing: 28) {
            if previewFirst { compactPreview(height: previewHeight) }
            heroCopy
                .frame(maxWidth: 430, alignment: .leading)
            if !previewFirst { compactPreview(height: previewHeight) }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }

    private func compactPreview(height: CGFloat) -> some View {
        bookPreview
            .frame(maxWidth: 360)
            .frame(height: height)
    }
    #endif

    private var sideBySide: some View {
        HStack(spacing: 64) {
            heroCopy
                .frame(maxWidth: .infinity, alignment: .leading)
            bookPreview
                .frame(maxWidth: .infinity)
                .frame(height: 320)
        }
        .padding(.horizontal, 56)
        // Tighter than the sides so the community links stay above the fold
        // on the iPhone Duo's inner display.
        .padding(.vertical, 28)
        .frame(maxWidth: 980)
    }

    private var heroCopy: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("PHOTOBOOKS", bundle: .module)
                .font(.caption.weight(.semibold))
                .tracking(2.4)
                .foregroundStyle(.secondary)
            Text("Turn your photos\ninto a book.", bundle: .module)
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .tracking(-1.2)
            Text("Choose the moments you love. We’ll arrange them into a polished book you can refine and print.", bundle: .module)
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                Button(action: onCreate) {
                    HStack {
                        Label(String(localized: "Create a new book", bundle: .module), systemImage: "plus")
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .font(.headline)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: 340)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .focusEffectDisabled()
                .accessibilityIdentifier("welcome-create")

                Button(action: onCreateFromFolder) {
                    Label(String(localized: "New book from a photo folder", bundle: .module),
                          systemImage: "folder.badge.plus")
                        .frame(maxWidth: 340, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .focusEffectDisabled()
                .help(Text("Pick a folder of photos and start a book from it", bundle: .module))
                .accessibilityIdentifier("welcome-create-from-folder")

                #if os(macOS)
                Button {
                    showOpenImporter = true
                } label: {
                    Label(String(localized: "Open an existing book", bundle: .module), systemImage: "folder")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("welcome-open")

                if let errorMessage {
                    Text(errorMessage).font(.callout).foregroundStyle(.red)
                }
                #endif

                Button(action: onOpenProfile) {
                    Label(String(localized: "Books and purchases", bundle: .module), systemImage: "books.vertical")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(Text("See how many books you have left, and buy more", bundle: .module))
                .accessibilityIdentifier("welcome-profile")
            }

            VStack(alignment: .leading, spacing: 14) {
                Link(destination: GraphicMeatBrand.websiteURL) {
                    HStack(spacing: 10) {
                        GraphicMeatBrand.logo
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Made by Graphic Meat", bundle: .module)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(verbatim: "graphicmeat.com")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Visit graphicmeat.com", bundle: .module))
                .accessibilityLabel(Text("Visit Graphic Meat website", bundle: .module))
                .accessibilityIdentifier("welcome-credit")

                communityLinks
            }
        }
    }

    private var communityLinks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Found a bug, have an idea, or just want to say hi?", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // A narrow phone (iPhone Duo folded) stacks the links instead of
            // truncating them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { communityLinkItems }
                VStack(alignment: .leading, spacing: 10) { communityLinkItems }
            }
            .font(.callout.weight(.medium))
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var communityLinkItems: some View {
        Link(destination: GraphicMeatBrand.discordURL) {
            Label { Text(verbatim: "Discord") } icon: { Image(systemName: "bubble.left.and.bubble.right") }
        }
        .accessibilityIdentifier("welcome-discord")
        Link(destination: GraphicMeatBrand.feedbackEmailURL) {
            Label(String(localized: "Email", bundle: .module), systemImage: "envelope")
        }
        .accessibilityIdentifier("welcome-email")
        Link(destination: GraphicMeatBrand.reportBugURL) {
            Label(String(localized: "GitHub issues", bundle: .module), systemImage: "ladybug")
        }
        .accessibilityIdentifier("welcome-issues")
    }

    private var bookPreview: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 400, geometry.size.height / 320)

            ZStack {
                RoundedRectangle(cornerRadius: 28)
                    .fill(Color.accentColor.opacity(0.10))
                    .frame(width: 330, height: 260)
                    .rotationEffect(.degrees(5))
                HStack(spacing: 3) {
                    previewPage(alignment: .trailing)
                    previewPage(alignment: .leading)
                }
                .padding(14)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.16), radius: 22, y: 12)
                .rotationEffect(.degrees(-3))
            }
            .frame(width: 400, height: 320)
            .scaleEffect(scale)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }

    private func previewPage(alignment: Alignment) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.8),
                                              Color.orange.opacity(0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.18))
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.28))
            }
            .frame(height: 62)
        }
        .frame(width: 150, height: 210, alignment: alignment)
    }

    #if os(macOS)
    private func openProject(at url: URL) {
        errorMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { try await openDocument(at: url) }
            catch { errorMessage = error.localizedDescription }
        }
    }
    #endif
}
