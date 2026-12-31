import PhotoBookCore
import PhotoBookRender
import SwiftUI
import ModelLayer

/// Action row over the selected text box: Edit, Lock/Unlock, Delete.
struct TextActionsPopover: View {
    /// Observed here: the editor model doesn't publish changes to the book,
    /// so the lock, frame and style would show their old state.
    @ObservedObject var document: BookDocument
    let editor: BookEditorModel
    /// Shows the format panel.
    let onFormat: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            button(String(localized: "Edit", bundle: .module), systemImage: "character.cursor.ibeam",
                   help: String(localized: "Type in this text", bundle: .module),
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
            button(String(localized: "Format", bundle: .module), systemImage: "paintbrush",
                   help: String(localized: "Font, color, spacing and lists of this text", bundle: .module),
                   id: "text-action-format", action: onFormat)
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
    let onFormat: () -> Void

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(SelectedSlotBoundsKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor, editor.selectedTextSlotID != nil, editor.typing == nil, !editor.isReplacing {
                    ActionsCardLayout(slot: proxy[anchor]) {
                        TextActionsPopover(document: document, editor: editor, onFormat: onFormat)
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
