import Credits
import PhotoBookCore
import SwiftUI

/// Width and height fields for a book size that isn't on the list, in the
/// units the user's region measures with.
struct CustomSizeView: View {
    let onPick: (PrintPreset) -> Void

    @State private var width: Double?
    @State private var height: Double?

    private let isMetric = Locale.current.measurementSystem != .us
    private var unitsPerInch: Double { isMetric ? 2.54 : 1 }

    private var preset: PrintPreset? {
        guard let width, let height else { return nil }
        return PresetLibrary.custom(SizeInches(width: width / unitsPerInch, height: height / unitsPerInch))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Custom Size", bundle: .module).font(.headline)
            HStack(spacing: 8) {
                field(String(localized: "Width", bundle: .module), value: $width, id: "custom-size-width")
                Text(verbatim: "×").foregroundStyle(.secondary)
                field(String(localized: "Height", bundle: .module), value: $height, id: "custom-size-height")
                Text(verbatim: isMetric ? "cm" : "in").foregroundStyle(.secondary)
                Button(String(localized: "Use This Size", bundle: .module)) {
                    if let preset { onPick(preset) }
                }
                .disabled(preset == nil)
                .accessibilityIdentifier("custom-size-use")
            }
            Text("Each side from \(limit(PresetLibrary.customSides.lowerBound)) to \(limit(PresetLibrary.customSides.upperBound)). Check that your print shop offers this size.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Removing the sponsor pages from a custom size uses \(BookPrice.customSize.credits) credits, also with Lifetime.", bundle: .module)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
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
