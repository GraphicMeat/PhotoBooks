import Credits
import SwiftUI

/// The packs on sale, one row each: the name with its price per book and
/// saving on the left, the price button on the right. The one pack list of
/// the app, shown by the book step and by "Books and purchases". Prices
/// and savings come from the storefront's offers, never from the app.
struct PackList: View {
    let offers: BookStepController.Offers
    let storeKind: StoreKind
    /// The pack being bought: progress on its button.
    let buying: BookPack?
    let buyEnabled: Bool
    /// `export-buy-` or `profile-buy-`, followed by the pack.
    let identifierPrefix: String
    let buy: (BookPack) -> Void

    @Environment(\.locale) private var locale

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
                VStack(spacing: 0) {
                    ForEach(Array(loaded.enumerated()), id: \.element.pack) { index, offer in
                        if index > 0 { Divider() }
                        row(offer, among: loaded)
                    }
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

    private func name(_ pack: BookPack) -> String {
        switch pack {
        case .books1: String(localized: "1 book", bundle: .module)
        case .books3: String(localized: "3 books", bundle: .module)
        case .books10: String(localized: "10 books", bundle: .module)
        case .lifetime: String(localized: "Lifetime", bundle: .module)
        }
    }

    private func detail(_ offer: PackOffer, among offers: [PackOffer]) -> PackOffer.DetailLine? {
        if offer.pack == .lifetime {
            let text = String(localized: "Every book, forever", bundle: .module)
            return PackOffer.DetailLine(text: text, spoken: text, saving: nil)
        }
        return offer.detailLine(among: offers, locale: locale)
    }

    private func row(_ offer: PackOffer, among offers: [PackOffer]) -> some View {
        let name = name(offer.pack)
        let running = buying == offer.pack
        let detail = detail(offer, among: offers)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.headline)
                if let detail {
                    Text(verbatim: detail.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text(verbatim: detail.spoken))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                buy(offer.pack)
            } label: {
                Text(verbatim: offer.displayPrice)
                    .monospacedDigit()
                    .opacity(running ? 0 : 1)
                    .overlay {
                        if running { ProgressView().controlSize(.small) }
                    }
            }
            .buttonStyle(.bordered)
            .accessibilityValue(running ? Text("In progress", bundle: .module) : Text(verbatim: ""))
            .disabled(!buyEnabled)
            .accessibilityLabel(buyLabel(name, offer, saving: detail?.saving))
            .help(Text("Buy \(name)", bundle: .module))
            .accessibilityIdentifier("\(identifierPrefix)\(offer.pack.rawValue)")
        }
        .padding(.vertical, 10)
    }

    /// "3 books, €9.99, save 33%" for VoiceOver.
    private func buyLabel(_ name: String, _ offer: PackOffer, saving: String?) -> Text {
        if let saving {
            return Text("\(name), \(offer.displayPrice), save \(saving)", bundle: .module,
                        comment: "VoiceOver: a pack's buy button with its saving.")
        }
        return Text("\(name), \(offer.displayPrice)", bundle: .module)
    }
}
