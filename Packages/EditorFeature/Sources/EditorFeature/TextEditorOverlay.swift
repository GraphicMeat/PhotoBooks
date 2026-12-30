import AppSupport
import EditCore
import ModelLayer
import PhotoBookCore
import SwiftUI

/// Zone-bound text editing: a draft `StyledText` plus the style bar
/// (font / size in real print points / color / alignment — D13). Done
/// commits through the editor model, which locks the slot. Presented as a
/// sheet by the browser for the model's `textEditingContext`.
struct TextEditorOverlay: View {
    let context: TextEditorContext
    let trimHeightInches: Double

    @Environment(BookEditorModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment

    @State private var draft: StyledText

    init(context: TextEditorContext, trimHeightInches: Double) {
        self.context = context
        self.trimHeightInches = trimHeightInches
        _draft = State(initialValue: context.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if context.isAutomatic {
                Text("This list updates itself from your chapter titles.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("text-editor-automatic")
            } else if context.isLongText {
                TextEditor(text: $draft.string)
                    .font(.body)
                    #if os(macOS)
                    .frame(minHeight: 260)
                    #else
                    // Low enough that Done stays above the keyboard on a phone held sideways.
                    .frame(minHeight: 44)
                    #endif
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(.quaternary) }
                    .accessibilityLabel(Text("Your text", bundle: .module))
                    .accessibilityIdentifier("text-editor-field")
            } else {
                TextField(placeholder, text: $draft.string, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("text-editor-field")
            }

            styleBar

            HStack {
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("text-editor-cancel")
                Button(String(localized: "Done", bundle: .module)) {
                    editor.commitText(context, text: draft)
                    dismiss()
                }
                // Return starts a new paragraph in long text.
                .keyboardShortcut(context.isLongText ? KeyboardShortcut(.return, modifiers: .command)
                                                     : .defaultAction)
                .help(doneHelp)
                .accessibilityIdentifier("text-editor-done")
            }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 460)
        #endif
    }

    /// The spine edits the BOOK title, not a caption on a frame.
    private var placeholder: String {
        context.target == .spine
            ? String(localized: "Title", bundle: .module)
            : String(localized: "Caption", bundle: .module)
    }

    private var doneHelp: Text {
        context.target == .spine
            ? Text("Save the title to the spine", bundle: .module)
            : Text("Save this caption to the frame", bundle: .module)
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
            ForEach(FontCatalog.families()) { family in
                Text(family.displayName).tag(family.postScriptName)
            }
        }
        .help(Text("Choose the typeface for this text", bundle: .module))
        .accessibilityIdentifier("text-editor-font")
    }

    /// Half a print point for body text, where 0.005 would jump 3 pt at a time.
    private var sizeStep: Double {
        context.isLongText ? 0.5 / (trimHeightInches * 72) : 0.005
    }

    /// `sizeStep` steps, DISPLAYED as print points on the current
    /// trim height (D13: 7 in trim → 0.05 shows as 25.2 pt).
    private var sizeStepper: some View {
        Stepper {
            Text(verbatim: displayPoints(pointSizeFactor: draft.pointSizeFactor, trimHeightInches: trimHeightInches)
                .formatted(.number.precision(.fractionLength(1))) + " pt")
                .monospacedDigit()
        } onIncrement: {
            draft.pointSizeFactor = min(0.2, draft.pointSizeFactor + sizeStep)
        } onDecrement: {
            draft.pointSizeFactor = max(0.005, draft.pointSizeFactor - sizeStep)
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
            Image(systemName: "text.alignleft").tag(PhotoBookCore.TextAlignment.leading)
            Image(systemName: "text.aligncenter").tag(PhotoBookCore.TextAlignment.center)
            Image(systemName: "text.alignright").tag(PhotoBookCore.TextAlignment.trailing)
        }
        .pickerStyle(.segmented)
        // On the Mac the label took the icons' room and broke in two.
        .labelsHidden()
        .frame(maxWidth: 140)
        .help(Text("Align the text left, center, or right", bundle: .module))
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
