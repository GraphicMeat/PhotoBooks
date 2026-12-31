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

extension SizeUnit {
    /// Where the user's choice is kept, and what it is before they choose.
    static let key = "custom-size-unit"
    static let regional: SizeUnit = Locale.current.measurementSystem == .us ? .inch : .cm
}

/// Width and height fields and the unit they are in.
private struct CustomSizeSheet: View {
    let onUse: (PrintPreset) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SizeUnit.key) private var unit = SizeUnit.regional
    @State private var width: Double?
    @State private var height: Double?
    @FocusState private var isWidthFocused: Bool

    init(current: PrintPreset?, onUse: @escaping (PrintPreset) -> Void) {
        self.onUse = onUse
        let unit = UserDefaults.standard.string(forKey: SizeUnit.key).flatMap(SizeUnit.init) ?? .regional
        _width = State(initialValue: current.map { unit.value($0.trimSize.width) })
        _height = State(initialValue: current.map { unit.value($0.trimSize.height) })
    }

    private var preset: PrintPreset? {
        guard let width, let height else { return nil }
        return PresetLibrary.custom(SizeInches(width: unit.inches(width), height: unit.inches(height)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Specify Your Own Size", bundle: .module).font(.title2.bold())
            HStack(spacing: 8) {
                field(String(localized: "Width", bundle: .module), value: $width, id: "custom-size-width")
                    .focused($isWidthFocused)
                Text(verbatim: "×").foregroundStyle(.secondary)
                field(String(localized: "Height", bundle: .module), value: $height, id: "custom-size-height")
                Picker(selection: $unit) {
                    ForEach(SizeUnit.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
                } label: {
                    Text("Unit", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("custom-size-unit")
                #if os(iOS)
                // On iPad the segments close the keyboard, the sheet moves away
                // under the finger and the tap is lost. Buttons keep the
                // keyboard, so they take the taps.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay {
                    HStack(spacing: 0) {
                        ForEach(SizeUnit.allCases, id: \.self) { choice in
                            Button { unit = choice } label: { Color.clear.contentShape(Rectangle()) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: choice.rawValue))
                                .accessibilityAddTraits(choice == unit ? .isSelected : [])
                                .accessibilityIdentifier("custom-size-unit-\(choice.rawValue)")
                        }
                    }
                }
                #endif
            }
            Text("Each side from \(limit(unit.limits.lowerBound)) to \(limit(unit.limits.upperBound)). Check that your print shop offers this size.", bundle: .module)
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
        // The book stays as big as it is; only the numbers change.
        .onChange(of: unit) { old, new in
            width = width.map { new.value(old.inches($0)) }
            height = height.map { new.value(old.inches($0)) }
        }
    }

    private func limit(_ value: Double) -> String { "\(value.formatted()) \(unit.rawValue)" }

    private func field(_ title: String, value: Binding<Double?>, id: String) -> some View {
        TextField(title, value: value, format: unit.fieldFormat)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 60, maxWidth: 100)
            #if os(iOS)
            .keyboardType(.decimalPad)
            #endif
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(id)
    }
}
