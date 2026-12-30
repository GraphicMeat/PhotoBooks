import Credits
import PhotoBookCore
import SwiftUI

/// Width and height fields for a book size that isn't on the list, in the
/// units the user's region measures with.
struct CustomSizeView: View {
    private let isSelected: Bool
    private let onPick: (PrintPreset) -> Void

    @State private var width: Double?
    @State private var height: Double?

    /// `current` = the book's own size, if it has one, to start from.
    init(current: PrintPreset? = nil, onPick: @escaping (PrintPreset) -> Void) {
        isSelected = current != nil
        self.onPick = onPick
        let units = Locale.current.measurementSystem != .us ? 2.54 : 1
        func shown(_ inches: Double) -> Double { (inches * units * 100).rounded() / 100 }
        _width = State(initialValue: current.map { shown($0.trimSize.width) })
        _height = State(initialValue: current.map { shown($0.trimSize.height) })
    }

    private let isMetric = Locale.current.measurementSystem != .us
    private var unitsPerInch: Double { isMetric ? 2.54 : 1 }

    private var preset: PrintPreset? {
        guard let width, let height else { return nil }
        return PresetLibrary.custom(SizeInches(width: width / unitsPerInch, height: height / unitsPerInch))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "Specify Your Own Size", bundle: .module), systemImage: "ruler").font(.title3.bold())
            // The button goes under the fields on a phone.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { fields; useButton }
                VStack(alignment: .leading, spacing: 8) { HStack(spacing: 8) { fields }; useButton }
            }
            Text("Each side from \(limit(PresetLibrary.customSides.lowerBound)) to \(limit(PresetLibrary.customSides.upperBound)). Check that your print shop offers this size.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Removing the sponsor pages from a custom size uses \(BookPrice.customSize.credits) credits, also with Lifetime.", bundle: .module)
                .font(.callout)
        }
        // A card like the sizes below it. The padding also keeps the scroll
        // view's edge from cutting the fields' focus ring.
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.18), lineWidth: isSelected ? 2 : 1)
        }
    }

    @ViewBuilder private var fields: some View {
        field(String(localized: "Width", bundle: .module), value: $width, id: "custom-size-width")
        Text(verbatim: "×").foregroundStyle(.secondary)
        field(String(localized: "Height", bundle: .module), value: $height, id: "custom-size-height")
        Text(verbatim: isMetric ? "cm" : "in").foregroundStyle(.secondary)
    }

    private var useButton: some View {
        Button(String(localized: "Use This Size", bundle: .module)) {
            if let preset { onPick(preset) }
        }
        .fixedSize()
        .buttonStyle(.borderedProminent)
        .disabled(preset == nil)
        .accessibilityIdentifier("custom-size-use")
    }

    private func limit(_ inches: Double) -> String {
        let value = inches * unitsPerInch
        // Inward, so the shown limit is never refused.
        let shown = inches == PresetLibrary.customSides.lowerBound ? (value * 10).rounded(.up) / 10 : (value * 10).rounded(.down) / 10
        return shown.formatted() + (isMetric ? " cm" : " in")
    }

    private func field(_ title: String, value: Binding<Double?>, id: String) -> some View {
        TextField(title, value: value, format: .number)
            .textFieldStyle(.roundedBorder)
            .frame(width: 90)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(id)
    }
}
