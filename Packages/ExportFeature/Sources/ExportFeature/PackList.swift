import Credits
import SwiftUI

/// The packs on sale, one large card each: its picture, its name, what it
/// saves, and the price below. The one pack list of the app, shown by the
/// book step and by "Books and purchases". Prices and savings come from the
/// storefront's offers, never from the app.
struct PackList: View {
    let offers: BookStepController.Offers
    let storeKind: StoreKind
    /// The pack being bought: progress on its card.
    let buying: BookPack?
    let buyEnabled: Bool
    /// `export-buy-` or `profile-buy-`, followed by the pack.
    let identifierPrefix: String
    let buy: (BookPack) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch offers {
        case .unavailable:
            // The book step shows its own screen for this; the profile page
            // shows the same line here.
            BookStepNote(tone: .warning, systemImage: "wifi.slash",
                         text: String(localized: "Prices can’t be loaded right now.", bundle: .module))
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Text("Loading prices", bundle: .module))
        case .loaded(let loaded):
            VStack(alignment: .leading, spacing: 16) {
                cards(loaded)
                if loaded.contains(where: { $0.pack == .lifetime }) {
                    Text(verbatim: Self.lifetimeLimits)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if storeKind == .direct {
                    Text("Opens a secure payment page in your browser.", bundle: .module)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static var lifetimeLimits: String {
        String(localized: "Lifetime covers photo books in standard sizes with up to \(BookPrice.wordLimit) words. Custom sizes and longer texts use credits.",
               bundle: .module)
    }

    /// All in one row where they fit, otherwise two in a row (iPhone), or
    /// one with very large text.
    @ViewBuilder
    private func cards(_ offers: [PackOffer]) -> some View {
        if typeSize.isAccessibilitySize {
            rows(offers, of: 1)
        } else {
            ViewThatFits(in: .horizontal) {
                rows(offers, of: offers.count)
                rows(offers, of: 2)
            }
        }
    }

    private func rows(_ offers: [PackOffer], of columns: Int) -> some View {
        VStack(spacing: 12) {
            ForEach(Array(stride(from: 0, to: offers.count, by: max(1, columns))), id: \.self) { start in
                HStack(spacing: 12) {
                    ForEach(offers[start..<min(start + columns, offers.count)], id: \.pack) { offer in
                        card(offer, among: offers)
                    }
                }
                // Cards of a row are as tall as the tallest one.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func name(_ pack: BookPack) -> String {
        switch pack {
        case .books1: String(localized: "1 book", bundle: .module)
        case .books3: String(localized: "3 books", bundle: .module)
        case .books10: String(localized: "10 books", bundle: .module)
        case .lifetime: String(localized: "Lifetime", bundle: .module)
        }
    }

    private func card(_ offer: PackOffer, among offers: [PackOffer]) -> some View {
        let name = name(offer.pack)
        let running = buying == offer.pack
        let saving = offer.saving(among: offers, locale: locale)
        let forever = offer.pack == .lifetime ? String(localized: "Every photo book, forever", bundle: .module) : nil
        let perBook = offer.pricePerBook(locale: locale).map { String(localized: "\($0) a book", bundle: .module) }
        return Button {
            buy(offer.pack)
        } label: {
            PackCard(picture: "pack-\(offer.pack.rawValue)", name: name,
                     highlight: forever ?? saving.map {
                         String(localized: "Save \($0)", bundle: .module, comment: "A badge on a pack: its saving against single books.")
                     },
                     highlightTint: offer.pack == .lifetime ? PackCard.teal : PackCard.red,
                     detail: perBook, price: offer.displayPrice, running: running)
        }
        .buttonStyle(PackCardStyle())
        .disabled(!buyEnabled)
        .accessibilityLabel(buyLabel(name, offer, saving: saving))
        .accessibilityValue(running ? Text("In progress", bundle: .module) : Text(verbatim: forever ?? perBook ?? ""))
        .help(Text("Buy \(name)", bundle: .module))
        .accessibilityIdentifier("\(identifierPrefix)\(offer.pack.rawValue)")
    }

    /// "3 books, €12.00, save 20%" for VoiceOver.
    private func buyLabel(_ name: String, _ offer: PackOffer, saving: String?) -> Text {
        if let saving {
            return Text("\(name), \(offer.displayPrice), save \(saving)", bundle: .module,
                        comment: "VoiceOver: a pack's buy button with its saving.")
        }
        return Text("\(name), \(offer.displayPrice)", bundle: .module)
    }
}

// MARK: - Card

/// What a pack's button shows. The price sits at the bottom of every card,
/// so the prices of a row line up.
private struct PackCard: View {
    /// The covers' own red and teal, dark enough for white text.
    static let red = Color(red: 0.78, green: 0.16, blue: 0.18)
    static let teal = Color(red: 0.05, green: 0.33, blue: 0.35)

    let picture: String
    let name: String
    let highlight: String?
    let highlightTint: Color
    let detail: String?
    let price: String
    let running: Bool

    @ScaledMetric(relativeTo: .title3) private var pictureHeight: CGFloat = 116

    var body: some View {
        VStack(spacing: 8) {
            Image(picture, bundle: .module)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: pictureHeight)
                .accessibilityHidden(true)
            Text(verbatim: name)
                .font(.title3.weight(.bold))
            if let highlight {
                Text(verbatim: highlight)
                    .font(.headline.weight(.heavy))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(highlightTint, in: RoundedRectangle(cornerRadius: 12))
            }
            if let detail {
                Text(verbatim: detail)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text(verbatim: price)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(.white)
                .opacity(running ? 0 : 1)
                .overlay {
                    if running { ProgressView().controlSize(.small).tint(.white) }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.blue, in: RoundedRectangle(cornerRadius: 9))
        }
        .multilineTextAlignment(.center)
        .padding(10)
        .frame(minWidth: 140, idealWidth: 140, maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PackCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Card(configuration: configuration)
    }

    private struct Card: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14) }

        var body: some View {
            configuration.label
                .background(.quaternary.opacity(hovering && isEnabled ? 0.9 : 0.5), in: shape)
                .contentShape(shape)
                #if os(macOS)
                .contentShape(.focusEffect, shape)
                #endif
                .opacity(isEnabled ? 1 : 0.5)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}
