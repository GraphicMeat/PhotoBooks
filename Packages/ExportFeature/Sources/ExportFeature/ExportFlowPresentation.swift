import ModelLayer
import SwiftUI

public extension View {
    /// The entire export flow stays over the main view, from setup to completion.
    /// - Parameter onOpenProfile: Opens "Books and purchases" from the book
    ///   step. Nil: the window's `openProfile`, when it has one.
    func exportFlow(model: ExportModel, editor: BookEditorModel,
                    onOpenProfile: (() -> Void)? = nil) -> some View {
        modifier(ExportFlowPresentation(model: model, editor: editor, onOpenProfile: onOpenProfile))
    }
}

private struct ExportFlowPresentation: ViewModifier {
    let model: ExportModel
    let editor: BookEditorModel
    let onOpenProfile: (() -> Void)?
    @Environment(\.openProfile) private var openProfile

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(model.isFlowPresented)
            .allowsHitTesting(!model.isFlowPresented)
            // Hit testing does not switch off keyboard shortcuts: the editor's
            // own Escape button would take Escape from the flow's Cancel.
            .disabled(model.isFlowPresented)
            .overlay {
                if model.isFlowPresented {
                    ExportFlowView(model: model, editor: editor, onOpenProfile: onOpenProfile ?? openProfile.map { open in { open() } })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.background)
                        // An identifier on a container erases every descendant's
                        // own identifier unless the container is declared as one
                        // — without this, "preflight-continue" and friends
                        // vanish from the accessibility tree.
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("export-flow-overlay")
                }
            }
            #if os(macOS)
            .toolbar(model.isFlowPresented ? .hidden : .automatic, for: .windowToolbar)
            #else
            .toolbar(model.isFlowPresented ? .hidden : .automatic, for: .navigationBar)
            #endif
    }
}
