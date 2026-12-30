import Credits
import PhotoBookCore
import SwiftUI

/// A card like the ready sizes; it asks for width and height in a sheet and
/// then shows the size the user typed.
struct CustomSizeCard: View {
    /// The book's own size, if it has one.
    let current: PrintPreset?
    let onPick: (PrintPreset) -> Void

    @State private var isEntering = false
    @State private var entered: PrintPreset?

    var body: some View {
        Button { isEntering = true } label: {
            PresetCard(preset: current, isCurrent: current != nil)
        }
        .buttonStyle(.plain)
        .help(Text("Specify Your Own Size", bundle: .module))
        .accessibilityValue(current != nil ? Text("Selected", bundle: .module) : Text("Not selected", bundle: .module))
        .accessibilityIdentifier("preset-custom")
        // Picked once the sheet is gone: Book Format closes itself then.
        .sheet(isPresented: $isEntering, onDismiss: {
            if let entered { onPick(entered) }
            entered = nil
        }) {
            CustomSizeSheet(current: current) { entered = $0 }
        }
    }
}

/// Width and height fields, in the units the user's region measures with.
private struct CustomSizeSheet: View {
    let onUse: (PrintPreset) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var width: Double?
    @State private var height: Double?
    @FocusState private var isWidthFocused: Bool

    init(current: PrintPreset?, onUse: @escaping (PrintPreset) -> Void) {
        self.onUse = onUse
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
        VStack(alignment: .leading, spacing: 14) {
            Text("Specify Your Own Size", bundle: .module).font(.title2.bold())
            HStack(spacing: 8) {
                field(String(localized: "Width", bundle: .module), value: $width, id: "custom-size-width")
                    .focused($isWidthFocused)
                Text(verbatim: "×").foregroundStyle(.secondary)
                field(String(localized: "Height", bundle: .module), value: $height, id: "custom-size-height")
                Text(verbatim: isMetric ? "cm" : "in").foregroundStyle(.secondary)
            }
            Text("Each side from \(limit(PresetLibrary.customSides.lowerBound)) to \(limit(PresetLibrary.customSides.upperBound)). Check that your print shop offers this size.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Removing the sponsor pages from a custom size uses \(BookPrice.customSize.credits) credits, also with Lifetime.", bundle: .module)
                .font(.callout)
            HStack {
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("custom-size-cancel")
                Spacer()
                Button(String(localized: "Use This Size", bundle: .module)) {
                    if let preset { onUse(preset) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(preset == nil)
                .accessibilityIdentifier("custom-size-use")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        #if os(macOS)
        .frame(width: 400)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { isWidthFocused = true }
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
            .frame(width: 100)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(id)
    }
}
