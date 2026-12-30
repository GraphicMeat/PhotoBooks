import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SetupFeature
import SwiftUI

/// Where a page from a design goes.
struct TemplatePageTarget: Identifiable {
    let pageID: UUID
    let before: Bool
    var id: UUID { pageID }
}

/// Right click or long press on a page, in the page list and in the editor.
struct PageMenu: View {
    let page: Page
    let editor: BookEditorModel
    let onInsertFromTemplate: (TemplatePageTarget) -> Void

    var body: some View {
        if page.isBlank {
            EmptyPageButtons(pageID: page.id, editor: editor)
            Divider()
        }
        // The cover stays first.
        if page.role != .cover {
            Button(String(localized: "Insert Page Before", bundle: .module), systemImage: "arrow.up.doc") {
                editor.insertPage(beside: page.id, before: true)
            }
            .accessibilityIdentifier("page-insert-before")
        }
        Button(String(localized: "Insert Page After", bundle: .module), systemImage: "arrow.down.doc") {
            editor.insertPage(beside: page.id, before: false)
        }
        .accessibilityIdentifier("page-insert-after")
        Menu {
            if page.role != .cover {
                Button(String(localized: "Before This Page…", bundle: .module)) { onInsertFromTemplate(.init(pageID: page.id, before: true)) }
                    .accessibilityIdentifier("page-template-before")
            }
            Button(String(localized: "After This Page…", bundle: .module)) { onInsertFromTemplate(.init(pageID: page.id, before: false)) }
                .accessibilityIdentifier("page-template-after")
        } label: {
            Label(String(localized: "Insert from Template", bundle: .module), systemImage: "doc.on.doc")
        }
        .accessibilityIdentifier("page-insert-template")
        Divider()
        Button(page.isLocked ? String(localized: "Unlock Page", bundle: .module) : String(localized: "Lock Page", bundle: .module),
               systemImage: page.isLocked ? "lock.open" : "lock") {
            editor.togglePageLock(page.id)
        }
    }
}

/// What can go on an empty page.
private struct EmptyPageButtons: View {
    let pageID: UUID
    let editor: BookEditorModel

    var body: some View {
        Button(String(localized: "Add Text", bundle: .module), systemImage: "textbox") {
            editor.addTextSlot(toPageID: pageID)
        }
        .accessibilityIdentifier("empty-page-text")
        Button(String(localized: "Add Photo", bundle: .module), systemImage: "photo") {
            editor.addPhotoPlace(toPageID: pageID, withText: false)
        }
        .accessibilityIdentifier("empty-page-photo")
        Button(String(localized: "Add Photo and Text", bundle: .module), systemImage: "text.below.photo") {
            editor.addPhotoPlace(toPageID: pageID, withText: true)
        }
        .accessibilityIdentifier("empty-page-photo-text")
    }
}

extension View {
    /// The page's menu, and on an empty page buttons for what can go there.
    func pageMenu(_ page: Page, editor: BookEditorModel, onInsertFromTemplate: @escaping (TemplatePageTarget) -> Void) -> some View {
        overlay {
            if page.isBlank {
                // Small pages get the symbols only; tiny ones still have the menu.
                ViewThatFits {
                    VStack(alignment: .leading, spacing: 10) { EmptyPageButtons(pageID: page.id, editor: editor) }
                        .fixedSize()
                        .padding(14)
                    HStack(spacing: 10) { EmptyPageButtons(pageID: page.id, editor: editor) }
                        .labelStyle(.iconOnly)
                        .fixedSize()
                        .padding(8)
                    Color.clear.frame(width: 0, height: 0)
                }
                .buttonStyle(.bordered)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .contextMenu { PageMenu(page: page, editor: editor, onInsertFromTemplate: onInsertFromTemplate) }
    }
}

/// Picks a design, then one of its pages, which goes into the book.
struct TemplatePageSheet: View {
    let target: TemplatePageTarget
    let editor: BookEditorModel
    let imageStore: any ImageStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var template: StarterTemplate?
    @State private var showsPages = false
    @State private var sample: (book: Book, pages: [EditMutations.TemplatePage])?

    var body: some View {
        NavigationStack {
            // The designs stay underneath, so Back returns to the same place.
            ZStack {
                TemplatePicker(selection: $template) { showsPages = true }
                    .opacity(showsPages ? 0 : 1)
                    .disabled(showsPages)
                    .accessibilityHidden(showsPages)
                if showsPages, let template { pages(of: template) }
            }
            .padding()
            .navigationTitle(Text("Insert from Template", bundle: .module))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // The document app adds a "<" here that closes the sheet, beside our own way back.
            .navigationBarBackButtonHidden()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                        .accessibilityIdentifier("template-page-cancel")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 760, minHeight: 420, idealHeight: 620)
        #endif
    }

    private func pages(of template: StarterTemplate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { showsPages = false } label: {
                    Label(String(localized: "All Designs", bundle: .module), systemImage: "chevron.backward")
                }
                .accessibilityIdentifier("template-page-back")
                Spacer()
                Text(verbatim: template.name).font(.headline)
            }
            Text("Choose a page. Photos that are not in the book yet go in; the sample text is yours to change.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
            FontNotice(fonts: template.fonts).clipShape(.rect(cornerRadius: 8))
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: horizontalSizeClass == .compact ? 140 : 200), spacing: 16)], spacing: 16) {
                    if let sample {
                        ForEach(Array(sample.pages.enumerated()), id: \.element.id) { index, item in
                            Button {
                                editor.insertTemplatePage(item, beside: target.pageID, before: target.before)
                                dismiss()
                            } label: {
                                HStack(spacing: 0) {
                                    ForEach(item.pages) { page in
                                        PageView(page: page, book: sample.book, preset: editor.preset, imageStore: imageStore, highlightedSlotID: nil)
                                    }
                                }
                                .overlay { Rectangle().stroke(Color.secondary.opacity(0.3), lineWidth: 1) }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("Page \(index + 1)", bundle: .module))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("template-page-\(index)")
                        }
                    }
                }
                .padding(4)
            }
        }
        .task(id: template.id) {
            sample = editor.templatePages(of: template, contentsTitle: String(localized: "Contents", bundle: .module))
        }
    }
}
