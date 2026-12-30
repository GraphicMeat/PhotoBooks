import ImageIO
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The finished designs a book can start from; nil = pages laid out around the photos.
struct TemplatePicker: View {
    @Binding var selection: StarterTemplate?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Book design", bundle: .module).font(.headline)
            Text("Let your photos shape the pages, or start from a finished design with sample text.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    card(nil)
                    ForEach(StarterTemplate.all) { card($0) }
                }
                .padding(2)
            }
            .frame(height: 176)
            .accessibilityIdentifier("setup-design-picker")
            if let selection { FontNotice(fonts: selection.fonts).clipShape(.rect(cornerRadius: 8)) }
        }
    }

    private func card(_ template: StarterTemplate?) -> some View {
        let isSelected = selection?.id == template?.id
        return Button { selection = template } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let template, let picture = Self.picture(of: template) {
                        picture.resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.primary.opacity(0.06))
                    }
                }
                .frame(width: 210, height: 124)
                .clipShape(.rect(cornerRadius: 6))
                HStack {
                    // Names of designs are the same in every language.
                    (template.map { Text(verbatim: $0.name) } ?? Text("Automatic", bundle: .module))
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
                .frame(width: 210)
            }
            .padding(8)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.18), lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(template.map { Text(verbatim: $0.name) } ?? Text("Automatic", bundle: .module))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("setup-design-\(template?.id ?? "automatic")")
    }

    /// Two facing pages of the design, rendered by the app's own PDF code.
    static func picture(of template: StarterTemplate) -> Image? {
        guard let url = Bundle.module.url(forResource: template.id, withExtension: "jpg", subdirectory: "Designs"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return Image(decorative: image, scale: 2)
    }
}

/// Offers to download the fonts a book needs and this device lacks. Shows
/// nothing when all are here; until then Core Text puts another font in.
public struct FontNotice: View {
    let fonts: Set<String>
    @State private var isDownloading = false
    @State private var failed = false

    public init(fonts: some Sequence<String>) { self.fonts = Set(fonts) }

    public var body: some View {
        let missing = DownloadedFonts.shared.missing(fonts)
        if !missing.isEmpty {
            HStack {
                Label(failed ? String(localized: "The fonts could not be downloaded. Check your internet connection and try again.", bundle: .module)
                        : String(localized: "This design uses fonts that are not on this device. Until you download them, another font takes their place.", bundle: .module),
                      systemImage: "textformat")
                Spacer()
                Button(String(localized: "Download from Google Fonts", bundle: .module)) {
                    isDownloading = true
                    Task {
                        do { try await DownloadedFonts.shared.download(missing); failed = false } catch { failed = true }
                        isDownloading = false
                    }
                }
                .disabled(isDownloading)
                .accessibilityIdentifier("download-fonts")
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(.yellow.opacity(0.25))
        }
    }
}
