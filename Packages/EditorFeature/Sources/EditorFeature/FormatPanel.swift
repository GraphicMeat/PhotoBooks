import AppSupport
import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// The format panel: how the selected text looks, laid out as in Pages. It
/// changes the selected letters while the user types, else the whole box.
struct FormatPanel: View {
    /// Observed here: the editor model doesn't publish changes to the book.
    @ObservedObject var document: BookDocument
    let editor: BookEditorModel
    /// Closes the panel, where nothing else does.
    var onClose: (() -> Void)?

    @State private var families: [FontCatalog.Family] = []
    @State private var faces: [FontCatalog.Face] = []

    private var format: TextFormat { editor.selectedFormat }
    private var style: BookStyle { document.book.style }
    private var font: (name: String, isBold: Bool, isItalic: Bool, hasBold: Bool, hasItalic: Bool) {
        TextTyping.font(of: format, style: style)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Format", bundle: .module).font(.headline)
                Spacer()
                if let onClose {
                    Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title3) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Done", bundle: .module))
                        .accessibilityIdentifier("format-close")
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()
            if editor.formattedText == nil {
                Text("Select a text to format it.", bundle: .module)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if editor.selectedTextSlotIsLocked {
                VStack(spacing: 12) {
                    Label(String(localized: "This text is locked.", bundle: .module), systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                    Button(String(localized: "Unlock", bundle: .module)) { editor.toggleSelectedTextSlotLock() }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        styleMenu
                        Divider()
                        fontRows
                        Divider()
                        color
                        Divider()
                        alignment
                        Divider()
                        spacing
                        Divider()
                        lists
                    }
                    .padding()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("format-panel")
        // Fonts can arrive while the book is open.
        .task(id: DownloadedFonts.shared.revision) { families = FontCatalog.families() }
        .task(id: "\(font.name) \(DownloadedFonts.shared.revision)") { faces = FontCatalog.faces(of: font.name) }
    }

    private func binding<Value>(_ get: @escaping (TextFormat) -> Value, _ set: @escaping (inout TextFormat, Value) -> Void) -> Binding<Value> {
        Binding(get: { get(editor.selectedFormat) }, set: { value in editor.changeFormat { set(&$0, value) } })
    }

    // MARK: Style of the book

    private var styleMenu: some View {
        Menu {
            ForEach([TextRole.title, .heading, .body, .caption], id: \.self) { role in
                Toggle(role.displayName, isOn: Binding(get: { editor.selectedTextRole == role }, set: { _ in editor.setSelectedTextRole(role) }))
            }
            if editor.selectedTextDiffersFromRole, let role = editor.selectedTextRole {
                Divider()
                Button(String(localized: "Update “\(role.displayName)” in the Whole Book", bundle: .module)) { editor.updateRoleFromSelectedText() }
                    .accessibilityIdentifier("format-update-style")
            }
        } label: {
            // A star, as in Pages: this box looks different from its style.
            Text(verbatim: (editor.selectedTextRole?.displayName ?? String(localized: "No Style", bundle: .module))
                + (editor.selectedTextDiffersFromRole ? "*" : ""))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.button)
        .disabled(!editor.canSetSelectedTextRole)
        .help(Text("Set this text in one of the book's styles", bundle: .module))
        .accessibilityIdentifier("text-action-style")
    }

    // MARK: Font

    /// The menu's entry for the font in use; "" = the book's own.
    private var familyTag: String {
        guard let name = format.fontName, !name.isEmpty else { return "" }
        return FontCatalog.family(of: name, in: families)?.postScriptName ?? name
    }

    @ViewBuilder private var fontRows: some View {
        Picker(String(localized: "Font", bundle: .module), selection: Binding(get: { familyTag }, set: { name in
            editor.changeFormat { $0.fontName = name }
        })) {
            Text("Book Default", bundle: .module).tag("")
            ForEach(families) { Text($0.displayName).tag($0.postScriptName) }
            if !familyTag.isEmpty, !families.contains(where: { $0.postScriptName == familyTag }) { Text(familyTag).tag(familyTag) }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(Text("Choose the typeface for this text", bundle: .module))
        .accessibilityIdentifier("text-editor-font")
        HStack {
            Picker(String(localized: "Typeface", bundle: .module), selection: Binding(get: { font.name }, set: { name in
                guard let face = faces.first(where: { $0.postScriptName == name }) else { return }
                editor.changeFormat {
                    $0.fontName = name
                    $0.isBold = face.isBold
                    $0.isItalic = face.isItalic
                }
            })) {
                ForEach(faces) { Text($0.name).tag($0.postScriptName) }
                if !faces.contains(where: { $0.postScriptName == font.name }) { Text(verbatim: "").tag(font.name) }
            }
            .labelsHidden()
            .accessibilityIdentifier("format-typeface")
            Spacer(minLength: 0)
            size
        }
        HStack(spacing: 6) {
            letterToggle("bold", String(localized: "Bold", bundle: .module), isOn: font.isBold, isAvailable: font.hasBold) { editor.toggleBold(in: style) }
            letterToggle("italic", String(localized: "Italic", bundle: .module), isOn: font.isItalic, isAvailable: font.hasItalic) { editor.toggleItalic(in: style) }
            letterToggle("underline", String(localized: "Underline", bundle: .module), isOn: format.isUnderlined == true) {
                editor.changeFormat { $0.isUnderlined = $0.isUnderlined != true }
            }
            letterToggle("strikethrough", String(localized: "Strikethrough", bundle: .module), isOn: format.isStruckThrough == true) {
                editor.changeFormat { $0.isStruckThrough = $0.isStruckThrough != true }
            }
        }
    }

    private func letterToggle(_ symbol: String, _ title: String, isOn: Bool, isAvailable: Bool = true, _ toggle: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(maxWidth: .infinity)
        }
        .toggleStyle(.button)
        .disabled(!isAvailable)
        .help(title)
        .accessibilityIdentifier("format-\(symbol)")
    }

    private var pageHeight: Double { editor.preset.trimSize.height }

    /// Print points of a fraction of the page height, and back.
    private func points(_ factor: Double) -> Double { displayPoints(pointSizeFactor: factor, trimHeightInches: pageHeight) }

    /// Half a point at a time, from 5 to 144 points.
    private var size: some View {
        let factor = editor.formattedText?.pointSizeFactor ?? 0.02
        let pointSize = Binding(get: { points(factor * (editor.selectedFormat.sizeScale ?? 1)) }, set: { value in
            editor.changeFormat { $0.sizeScale = pointSizeFactor(displayPoints: min(144, max(5, value)), trimHeightInches: pageHeight) / factor }
        })
        return number(pointSize, in: 5...144, step: 0.5, String(localized: "Size", bundle: .module), unit: " pt")
            .help(Text("Adjust the text size (shown in print points)", bundle: .module))
            .accessibilityIdentifier("text-editor-size")
    }

    private func number(_ value: Binding<Double>, in range: ClosedRange<Double>, step: Double, _ title: String, unit: String) -> some View {
        Stepper(value: value, in: range, step: step) {
            Text(verbatim: value.wrappedValue.formatted(.number.precision(.fractionLength(0...1))) + unit)
                .monospacedDigit()
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityLabel(title)
    }

    // MARK: Color and paragraph

    private var color: some View {
        ColorPicker(String(localized: "Text Color", bundle: .module), selection: binding(
            { Color(hex: $0.colorHex ?? "#000000") }, { $0.colorHex = $1.rgbHexString }
        ), supportsOpacity: false)
        .help(Text("Set the text color", bundle: .module))
        .accessibilityIdentifier("text-editor-color")
    }

    /// A quarter of an inch, on paper.
    private var indentStep: Double { 0.25 / pageHeight }

    private var alignment: some View {
        HStack {
            Picker(String(localized: "Alignment", bundle: .module), selection: binding({ $0.alignment ?? .leading }, { $0.alignment = $1 })) {
                TextAlignmentIcons()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(Text("Align the text left, center, right, or to both sides", bundle: .module))
            .accessibilityIdentifier("text-editor-alignment")
            ControlGroup {
                indentButton("decrease.indent", String(localized: "Decrease Indent", bundle: .module), by: -1)
                    .disabled((format.indent ?? 0) <= 0)
                indentButton("increase.indent", String(localized: "Increase Indent", bundle: .module), by: 1)
                    .disabled((format.indent ?? 0) > 6.5 * indentStep)
            }
            .fixedSize()
        }
    }

    private func indentButton(_ symbol: String, _ title: String, by steps: Double) -> some View {
        Button {
            editor.changeFormat {
                let indent = (($0.indent ?? 0) / indentStep + steps).rounded() * indentStep
                $0.indent = indent > 0 ? indent : nil
            }
        } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        }
        .help(title)
        .accessibilityIdentifier("format-\(symbol)")
    }

    @ViewBuilder private var spacing: some View {
        Text("Spacing", bundle: .module).font(.subheadline.weight(.semibold))
        row(String(localized: "Lines", bundle: .module)) {
            number(binding({ $0.lineSpacing ?? 1 }, { $0.lineSpacing = abs($1 - 1) < 0.01 ? nil : $1 }), in: 1...3, step: 0.1,
                   String(localized: "Lines", bundle: .module), unit: "")
                .accessibilityIdentifier("format-line-spacing")
        }
        row(String(localized: "Before Paragraph", bundle: .module)) {
            paragraphSpace(\.spaceBefore, String(localized: "Before Paragraph", bundle: .module)).accessibilityIdentifier("format-space-before")
        }
        row(String(localized: "After Paragraph", bundle: .module)) {
            paragraphSpace(\.spaceAfter, String(localized: "After Paragraph", bundle: .module)).accessibilityIdentifier("format-space-after")
        }
    }

    private func paragraphSpace(_ path: WritableKeyPath<TextFormat, Double?>, _ title: String) -> some View {
        number(binding({ points($0[keyPath: path] ?? 0) }, {
            $0[keyPath: path] = $1 > 0 ? pointSizeFactor(displayPoints: $1, trimHeightInches: pageHeight) : nil
        }), in: 0...72, step: 1, title, unit: " pt")
    }

    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            control()
        }
    }

    // MARK: Lists and first letter

    @ViewBuilder private var lists: some View {
        row(String(localized: "Bullets & Lists", bundle: .module)) {
            Picker(String(localized: "Bullets & Lists", bundle: .module), selection: binding({ $0.list ?? TextList.none }, { $0.list = $1 })) {
                Text("None", bundle: .module).tag(TextList.none)
                Text("Bullets", bundle: .module).tag(TextList.bullet)
                Text("Dashes", bundle: .module).tag(TextList.dash)
                Text("Numbers", bundle: .module).tag(TextList.number)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("format-list")
        }
        Toggle(String(localized: "Drop Cap", bundle: .module), isOn: Binding(
            get: { editor.formattedText?.hasDropCap == true }, set: { editor.setSelectedDropCap($0) }
        ))
        .help(Text("Makes the first letter three lines high", bundle: .module))
        .accessibilityIdentifier("format-drop-cap")
    }
}

#if os(iOS)
/// Typing on a phone, where text on the page is too small to type in: the
/// text large, and the format panel in place of the keyboard, as in Pages.
struct TypingSheet: View {
    @ObservedObject var document: BookDocument
    let editor: BookEditorModel
    @State private var showsFormat = false
    /// Still shown while the sheet closes, when typing has ended.
    @State private var last: Typing?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let typing = editor.typing ?? last, let page = document.book.pages.first(where: { $0.textSlots.contains { $0.id == typing.slotID } }),
                   let slot = page.textSlots.first(where: { $0.id == typing.slotID }) {
                    let factor = typing.text.pointSizeFactor
                    // Easy to read, whatever its size on the page.
                    let size = min(34, max(17, displayPoints(pointSizeFactor: factor, trimHeightInches: editor.preset.trimSize.height)))
                    RichTextView(slot: slot.typed(typing.text), style: document.book.style, renderHeight: size / max(factor, 0.001),
                                 editor: editor, typing: typing, scrolls: true, onBegin: { showsFormat = false })
                        .padding()
                        .background(Color(hex: BookStyle.typingBackgroundHex(
                            page: slot.isBoxed == true ? "#FFFFFF" : document.book.backgroundHex(of: page), text: typing.text.colorHex)))
                }
                if showsFormat {
                    Divider()
                    FormatPanel(document: document, editor: editor).frame(height: 330)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()  // the document adds a "<" that looks like leaving the book
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { editor.cancelTextEditing() }
                        .accessibilityIdentifier("text-editor-cancel")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(String(localized: "Format", bundle: .module), systemImage: "paintbrush") {
                        showsFormat.toggle()
                        if showsFormat {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }
                    .accessibilityIdentifier("text-editor-format")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { editor.endTextEditing() }
                        .accessibilityIdentifier("text-editor-done")
                }
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: editor.typing?.text, initial: true) { if let typing = editor.typing { last = typing } }
    }
}
#endif
