import PhotoBookCore
import PhotoBookRender
import SwiftUI
import ModelLayer

/// Action row over the selected text box: Edit, Lock/Unlock, Delete.
struct TextActionsPopover: View {
    /// Observed here: the editor model doesn't publish changes to the book,
    /// so the lock, frame and style would show their old state.
    @ObservedObject var document: BookDocument
    @Bindable var editor: BookEditorModel

    var body: some View {
        HStack(spacing: 4) {
            button(String(localized: "Edit", bundle: .module), systemImage: "character.cursor.ibeam",
                   help: String(localized: "Edit this caption's text and style", bundle: .module),
                   id: "text-action-edit", disabled: editor.selectedTextSlotIsLocked) {
                if let id = editor.selectedTextSlotID { editor.beginTextEditing(id) }
            }
            button(editor.selectedTextSlotIsLocked ? String(localized: "Unlock", bundle: .module) : String(localized: "Lock", bundle: .module),
                   systemImage: editor.selectedTextSlotIsLocked ? "lock.fill" : "lock.open",
                   help: editor.selectedTextSlotIsLocked
                        ? String(localized: "Unlock this text box", bundle: .module)
                        : String(localized: "Lock this text box: it can't be changed or moved", bundle: .module),
                   id: "text-action-lock") {
                editor.toggleSelectedTextSlotLock()
            }
            Menu {
                ForEach([TextRole.title, .heading, .body, .caption], id: \.self) { role in
                    Toggle(role.displayName, isOn: Binding(get: { editor.selectedTextRole == role },
                                                           set: { _ in editor.setSelectedTextRole(role) }))
                }
            } label: {
                Label(String(localized: "Text Style", bundle: .module), systemImage: "textformat")
                    .padding(4)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(!editor.canSetSelectedTextRole)
            .help(Text("Set this text in one of the book's styles", bundle: .module))
            .accessibilityIdentifier("text-action-style")
            button(editor.selectedTextIsFramed ? String(localized: "Remove Frame", bundle: .module) : String(localized: "Add Frame", bundle: .module),
                   systemImage: editor.selectedTextIsFramed ? "square.fill" : "square",
                   help: String(localized: "White box with a frame, easy to read on a photo", bundle: .module),
                   id: "text-action-frame", disabled: editor.selectedTextSlotIsLocked) {
                editor.toggleSelectedTextFrame()
            }
            Divider().frame(height: 20)
            button(String(localized: "Delete", bundle: .module), systemImage: "trash",
                   help: String(localized: "Delete this text box", bundle: .module),
                   id: "text-action-delete", disabled: editor.selectedTextSlotIsLocked) {
                editor.removeSelectedTextSlot()
            }
        }
        .padding(6)
        .labelStyle(.iconOnly)
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func button(_ title: String, systemImage: String, help: String,
                        id: String, disabled: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(disabled)
        .help(help)
        .accessibilityIdentifier(id)
    }
}

/// Non-transient inline card over the selected text box (same rationale as
/// `PhotoActionsInlineOverlay`: NOT a `.popover`, so the move/resize handles
/// underneath stay draggable). Reuses `SelectedSlotBoundsKey`; only ever
/// active when a text slot is selected (photo selection is mutually exclusive).
struct TextActionsInlineOverlay: ViewModifier {
    let document: BookDocument
    let editor: BookEditorModel

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(SelectedSlotBoundsKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor, editor.selectedTextSlotID != nil, !editor.isReplacing {
                    ActionsCardLayout(slot: proxy[anchor]) {
                        TextActionsPopover(document: document, editor: editor)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
                            .shadow(radius: 8, y: 2)
                            // `.contain` first: a bare `accessibilityIdentifier` on a container
                            // OVERWRITES every descendant's identifier, which is what hid the
                            // spine, the back cover and these action buttons from the UI tests.
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("text-actions-popover")
                    }
                }
            }
        }
    }
}
