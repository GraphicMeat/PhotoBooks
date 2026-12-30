import AppSupport
import ModelLayer
import PhotoBookCore
import SwiftUI

/// "Text Styles…" sheet: how each kind of text looks in the whole book, and
/// what stands at the foot of its pages. Every change applies at once.
struct TextStylesView: View {
    /// Observed here: the editor model doesn't publish changes to the book.
    @ObservedObject var document: BookDocument
    @Environment(BookEditorModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var families = FontCatalog.families()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                ForEach(TextRole.allCases, id: \.self) { role in
                    Section(role.displayName) {
                        sample(role)
                        if role == .footer { footerRows }
                        styleRows(role)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("text-styles-done")
            }
            .padding()
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private func binding<Value>(_ role: TextRole, _ path: WritableKeyPath<TextStyle, Value>) -> Binding<Value> {
        Binding(get: { editor.textStyle(role)[keyPath: path] }, set: {
            var style = editor.textStyle(role)
            style[keyPath: path] = $0
            editor.setTextStyle(role, style)
        })
    }

    private func sample(_ role: TextRole) -> some View {
        let style = editor.textStyle(role)
        return Text(role.displayName)
            .font(.custom(style.fontName, fixedSize: min(30, points(style.pointSizeFactor))))
            .tracking((style.tracking ?? 0) * min(30, points(style.pointSizeFactor)))
            .foregroundStyle(Color(hex: style.colorHex))
            .frame(maxWidth: .infinity)
            .padding(8)
            // Paper, so dark text reads in dark mode too.
            .background(.white, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }

    private func points(_ factor: Double) -> Double { factor * editor.preset.trimSize.height * 72 }

    @ViewBuilder private func styleRows(_ role: TextRole) -> some View {
        Picker(String(localized: "Font", bundle: .module), selection: binding(role, \.fontName)) {
            Text("Book Default", bundle: .module).tag("")
            ForEach(families) { Text($0.displayName).tag($0.postScriptName) }
            // The family's list has one font each; another one keeps its name.
            let name = editor.textStyle(role).fontName
            if !name.isEmpty, !families.contains(where: { $0.postScriptName == name }) {
                Text(name).tag(name)
            }
        }
        Stepper(value: Binding(get: { points(editor.textStyle(role).pointSizeFactor) }, set: {
            binding(role, \.pointSizeFactor).wrappedValue = $0 / (editor.preset.trimSize.height * 72)
        }), in: 5...96, step: 0.5) {
            LabeledContent(String(localized: "Size", bundle: .module)) {
                Text(verbatim: points(editor.textStyle(role).pointSizeFactor).formatted(.number.precision(.fractionLength(0...1))) + " pt")
            }
        }
        Stepper(value: Binding(get: { editor.textStyle(role).tracking ?? 0 }, set: {
            binding(role, \.tracking).wrappedValue = abs($0) < 0.001 ? nil : $0
        }), in: -0.05...0.5, step: 0.01) {
            LabeledContent(String(localized: "Letter Spacing", bundle: .module)) {
                Text((editor.textStyle(role).tracking ?? 0).formatted(.percent.precision(.fractionLength(0))))
            }
        }
        ColorPicker(String(localized: "Color", bundle: .module), selection: Binding(
            get: { Color(hex: editor.textStyle(role).colorHex) },
            set: { binding(role, \.colorHex).wrappedValue = $0.rgbHexString }
        ), supportsOpacity: false)
        if role != .footer {
            Picker(String(localized: "Alignment", bundle: .module), selection: binding(role, \.alignment)) {
                TextAlignmentIcons()
            }
            .pickerStyle(.segmented)
        }
        if role == .title || role == .heading {
            Toggle(String(localized: "Dotted Line Below", bundle: .module), isOn: flag(role, \.isRuled))
        }
        if role == .body || role == .caption {
            Toggle(isOn: flag(role, \.hasLeadIn)) {
                Text("Highlight First Words in Capitals", bundle: .module)
                Text("For example OPPOSITE or ABOVE", bundle: .module)
            }
        }
    }

    private func flag(_ role: TextRole, _ path: WritableKeyPath<TextStyle, Bool?>) -> Binding<Bool> {
        Binding(get: { binding(role, path).wrappedValue == true }, set: { binding(role, path).wrappedValue = $0 ? true : nil })
    }

    private func footer<Value>(_ path: WritableKeyPath<FooterStyle, Value>) -> Binding<Value> {
        Binding(get: { editor.footer[keyPath: path] }, set: {
            var footer = editor.footer
            footer[keyPath: path] = $0
            editor.setFooter(footer)
        })
    }

    @ViewBuilder private var footerRows: some View {
        Picker(String(localized: "Page Numbers", bundle: .module), selection: footer(\.pages)) {
            Text("All Pages", bundle: .module).tag(FooterStyle.Pages.all)
            Text("Odd Pages", bundle: .module).tag(FooterStyle.Pages.odd)
            Text("Even Pages", bundle: .module).tag(FooterStyle.Pages.even)
            Text("None", bundle: .module).tag(FooterStyle.Pages.none)
        }
        .accessibilityIdentifier("footer-pages")
        if editor.footer.pages != .none {
            namePicker(String(localized: "Name on Left Pages", bundle: .module), selection: footer(\.leftName))
            namePicker(String(localized: "Name on Right Pages", bundle: .module), selection: footer(\.rightName))
            Toggle(String(localized: "Dotted Line", bundle: .module), isOn: footer(\.isDotted))
                .accessibilityIdentifier("footer-dotted")
            Stepper(value: footer(\.firstNumber), in: 1...999) {
                LabeledContent(String(localized: "First Page Number", bundle: .module)) {
                    Text(editor.footer.firstNumber.formatted())
                }
            }
        }
    }

    private func namePicker(_ title: String, selection: Binding<FooterStyle.Name>) -> some View {
        Picker(title, selection: selection) {
            Text("None", bundle: .module).tag(FooterStyle.Name.none)
            Text("Book Title", bundle: .module).tag(FooterStyle.Name.bookTitle)
            Text("Section Name", bundle: .module).tag(FooterStyle.Name.section)
        }
    }
}

/// The choices of an alignment picker.
struct TextAlignmentIcons: View {
    var body: some View {
        Image(systemName: "text.alignleft").tag(PhotoBookCore.TextAlignment.leading)
        Image(systemName: "text.aligncenter").tag(PhotoBookCore.TextAlignment.center)
        Image(systemName: "text.alignright").tag(PhotoBookCore.TextAlignment.trailing)
        Image(systemName: "text.justify").tag(PhotoBookCore.TextAlignment.justified)
    }
}

extension TextRole {
    var displayName: String {
        switch self {
        case .title: String(localized: "Chapter Title", bundle: .module)
        case .heading: String(localized: "Heading", bundle: .module)
        case .body: String(localized: "Body Text", bundle: .module)
        case .caption: String(localized: "Caption", bundle: .module)
        case .footer: String(localized: "Footer", bundle: .module)
        }
    }
}
