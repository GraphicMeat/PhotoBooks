import ImageIO
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The finished designs a book can start from; nil = pages laid out around the photos.
struct TemplatePicker: View {
    @Binding var selection: StarterTemplate?
    @State private var group: StarterTemplate.Group?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Book design", bundle: .module).font(.headline)
                Spacer()
                Picker(selection: $group) {
                    Text("All designs", bundle: .module).tag(StarterTemplate.Group?.none)
                    ForEach(StarterTemplate.Group.allCases, id: \.self) { Text(Self.name(of: $0)).tag(Optional($0)) }
                } label: {
                    Text("Kind of design", bundle: .module)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityIdentifier("setup-design-group")
            }
            Text("Let your photos shape the pages, or start from a finished design with sample text.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(172)), count: 2), spacing: 12) {
                    card(nil)
                    ForEach(StarterTemplate.all.filter { group == nil || $0.group == group }) { card($0) }
                }
                .padding(6)      // room for a card's focus ring
            }
            .id(group)      // a new group starts at its first design
            .fixedSize(horizontal: false, vertical: true)      // as high as the cards, plus a scroll bar that always shows
            .accessibilityIdentifier("setup-design-picker")
        }
    }

    private static func name(of group: StarterTemplate.Group) -> String {
        switch group {
        case .quiet: String(localized: "Quiet", bundle: .module)
        case .classic: String(localized: "Classic", bundle: .module)
        case .modern: String(localized: "Modern", bundle: .module)
        case .bold: String(localized: "Bold", bundle: .module)
        case .dark: String(localized: "Dark", bundle: .module)
        case .colorful: String(localized: "Colorful", bundle: .module)
        case .vintage: String(localized: "Vintage", bundle: .module)
        case .stories: String(localized: "Stories", bundle: .module)
        case .grids: String(localized: "Many photos", bundle: .module)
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

/// Offers to download the fonts a book needs and this device lacks, and says
/// what one may do with them. Shows nothing when all are here, unless the
/// license is asked for; until then Core Text puts another font in.
public struct FontNotice: View {
    let fonts: Set<String>
    let alwaysShowsLicense: Bool
    @State private var isDownloading = false
    @State private var failed = false

    public init(fonts: some Sequence<String>, alwaysShowsLicense: Bool = false) {
        self.fonts = Set(fonts)
        self.alwaysShowsLicense = alwaysShowsLicense
    }

    public var body: some View {
        let missing = DownloadedFonts.shared.missing(fonts)
        if !missing.isEmpty || alwaysShowsLicense, let license = Self.license(of: fonts) {
            VStack(alignment: .leading, spacing: 6) {
                if !missing.isEmpty {
                    let message = Label(failed ? String(localized: "The fonts could not be downloaded. Check your internet connection and try again.", bundle: .module)
                                        : String(localized: "This design uses fonts that are not on this device. Until you download them, another font takes their place.", bundle: .module),
                                        systemImage: "textformat")
                    let button = Button(String(localized: "Download from Google Fonts", bundle: .module)) {
                        isDownloading = true
                        Task {
                            do { try await DownloadedFonts.shared.download(missing); failed = false } catch { failed = true }
                            isDownloading = false
                        }
                    }
                    .fixedSize()
                    #if os(iOS)
                    .bold()
                    .tint(.primary)  // blue is hard to read on the yellow
                    #endif
                    .disabled(isDownloading)
                    .accessibilityIdentifier("download-fonts")
                    // On a phone the button goes under the text.
                    ViewThatFits(in: .horizontal) {
                        HStack { message.frame(minWidth: 280, idealWidth: 280, maxWidth: .infinity, alignment: .leading); button }
                        VStack(alignment: .leading) { message; button }
                    }
                }
                Text(license)
                    .font(.caption)
                    .tint(.primary)
                    .accessibilityIdentifier("font-license")
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(missing.isEmpty ? Color.primary.opacity(0.06) : .yellow.opacity(0.25), ignoresSafeAreaEdges: [])
            .background(.background, ignoresSafeAreaEdges: [])  // or the text lies on the canvas color
        }
    }

    /// Links to each family's page and to the license; nil without Google fonts.
    static func license(of fonts: Set<String>) -> AttributedString? {
        let families = StarterTemplate.googleFamilies(of: fonts)
        guard !families.isEmpty else { return nil }
        let names = families.map { "[\($0.name)](\($0.page))" }.formatted(.list(type: .and, width: .narrow))
        let license = "[SIL Open Font License](https://openfontlicense.org/open-font-license-official-text/)"
        guard var note = try? AttributedString(markdown: String(localized: "Free for commercial use, also in books you print or sell. Fonts: \(names). License: \(license).", bundle: .module))
        else { return nil }
        // Links in the text's color, to read well on the notice; the line marks them.
        for run in note.runs where run.link != nil { note[run.range].underlineStyle = .single }
        return note
    }
}
