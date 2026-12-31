import AppSupport
import EditCore
import ModelLayer
import PhotoBookCore
import SwiftUI

/// The sheet of the spine title, which is the book's title: a draft with a
/// style bar (font, size in real print points, color, alignment). Text on the
/// pages is typed in place instead (`PageTextEditor`).
struct SpineEditorView: View {
    let trimHeightInches: Double

    @Environment(BookEditorModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment

    @State private var draft: StyledText

    init(context: SpineEditorContext, trimHeightInches: Double) {
        self.trimHeightInches = trimHeightInches
        _draft = State(initialValue: context.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(String(localized: "Title", bundle: .module), text: $draft.string, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .accessibilityIdentifier("text-editor-field")

            styleBar

            HStack {
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("text-editor-cancel")
                Button(String(localized: "Done", bundle: .module)) {
                    editor.commitSpine(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .help(Text("Save the title to the spine", bundle: .module))
                .accessibilityIdentifier("text-editor-done")
            }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 460)
        #endif
    }

    /// One row where it fits. A phone is too narrow for all four controls, so
    /// they take two rows there instead of squeezing their labels.
    private var styleBar: some View {
        #if os(macOS)
        singleRowStyleBar
        #else
        ViewThatFits(in: .horizontal) {
            singleRowStyleBar
            VStack(spacing: 12) {
                HStack(spacing: 16) {
                    fontPicker
                    Spacer(minLength: 0)
                    colorPicker
                }
                HStack(spacing: 16) {
                    sizeStepper
                    Spacer(minLength: 0)
                    alignmentPicker
                }
            }
        }
        #endif
    }

    private var singleRowStyleBar: some View {
        HStack(spacing: 16) {
            fontPicker.frame(maxWidth: 200)
            sizeStepper
            colorPicker
            alignmentPicker
        }
    }

    private var fontPicker: some View {
        Picker(String(localized: "Font", bundle: .module), selection: $draft.fontName) {
            Text("Book Default", bundle: .module).tag("")
            ForEach(FontCatalog.families(including: draft.fontName)) { family in
                Text(family.displayName).tag(family.postScriptName)
            }
        }
        .help(Text("Choose the typeface for this text", bundle: .module))
        .accessibilityIdentifier("text-editor-font")
    }

    /// Steps of 0.005, DISPLAYED as print points on the current
    /// trim height (D13: 7 in trim → 0.05 shows as 25.2 pt).
    private var sizeStepper: some View {
        Stepper {
            Text(verbatim: displayPoints(pointSizeFactor: draft.pointSizeFactor, trimHeightInches: trimHeightInches)
                .formatted(.number.precision(.fractionLength(1))) + " pt")
                .monospacedDigit()
        } onIncrement: {
            draft.pointSizeFactor = min(0.2, draft.pointSizeFactor + 0.005)
        } onDecrement: {
            draft.pointSizeFactor = max(0.005, draft.pointSizeFactor - 0.005)
        }
        .fixedSize()
        .help(Text("Adjust the text size (shown in print points)", bundle: .module))
        .accessibilityIdentifier("text-editor-size")
    }

    private var colorPicker: some View {
        ColorPicker(String(localized: "Color", bundle: .module), selection: colorBinding, supportsOpacity: false)
            .labelsHidden()
            .help(Text("Set the text color", bundle: .module))
            .accessibilityIdentifier("text-editor-color")
    }

    private var alignmentPicker: some View {
        Picker(String(localized: "Alignment", bundle: .module), selection: $draft.alignment) {
            TextAlignmentIcons()
        }
        .pickerStyle(.segmented)
        // On the Mac the label took the icons' room and broke in two.
        .labelsHidden()
        .frame(maxWidth: 170)
        .help(Text("Align the text left, center, right, or to both sides", bundle: .module))
        .accessibilityIdentifier("text-editor-alignment")
    }

    /// SwiftUI `Color` ↔ model "#RRGGBB" bridge (AppColorHex, round-trip
    /// tested). Resolving through the environment turns any picked color
    /// into concrete sRGB components.
    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                let c = AppColorHex.components(draft.colorHex) ?? (red: 0, green: 0, blue: 0)
                return Color(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: 1)
            },
            set: { newColor in
                let resolved = newColor.resolve(in: environment)
                draft.colorHex = AppColorHex.hex(red: Double(resolved.red),
                                                  green: Double(resolved.green),
                                                  blue: Double(resolved.blue))
            }
        )
    }
}
