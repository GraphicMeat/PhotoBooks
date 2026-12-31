import AppSupport
import Credits
import EditorFeature
import ExportFeature
import ModelLayer
import PhotoBookCore
import PhotoBookImport
import SetupFeature
import SwiftUI

/// Per-document-window session state: providers + image store + editor
/// model, and the app's one credits account. Lives in a `@StateObject` so the thumbnail cache and selection
/// survive view re-renders.
@MainActor
final class BookSession: ObservableObject {
    let providers: AppProviders
    let imageStore: AppImageStore
    let editor: BookEditorModel
    let exportModel: ExportModel
    let credits: CreditsAccount

    init(document: BookDocument, credits: CreditsAccount) {
        self.credits = credits
        let providers = AppProviders()
        self.providers = providers
        // The refProvider closure reads the document's thread-safe ref
        // snapshot — NOT `document.book` directly, which is main-actor-only.
        let imageStore = AppImageStore(
            fileSystemProvider: providers.fileSystem,
            photoKitProvider: providers.photoKit,
            refProvider: { [weak document] in document?.refsByID ?? [:] }
        )
        self.imageStore = imageStore
        self.editor = BookEditorModel(document: document,
                                      photoKitProvider: providers.photoKit)
        let editor = self.editor
        // The window's undo manager, which the browser hands to the editor.
        self.exportModel = ExportModel(document: document, imageStore: imageStore, credits: credits,
                                       undoManager: { [weak editor] in editor?.undoManager })
    }
}

/// Document root: empty book → setup flow; populated book → browser.
public struct ContentView: View {
    @ObservedObject var document: BookDocument
    @StateObject private var session: BookSession

    @State private var isCreating = false
    @State private var startInFolderPicker = false
    /// "Books and purchases" over this window.
    @State private var showsProfile = false

    /// - Parameter credits: The app's one account, shared by every window.
    public init(document: BookDocument, credits: CreditsAccount) {
        self.document = document
        _session = StateObject(wrappedValue: BookSession(document: document, credits: credits))
        #if DEBUG
        let startsInSetup = UserDefaults.standard.string(
            forKey: "ScreenshotSetupFixtureFolder") != nil
        _isCreating = State(initialValue: startsInSetup)
        #endif
    }

    private var openProfile: OpenProfileAction {
        OpenProfileAction(id: ObjectIdentifier(session), isPresented: showsProfile) { showsProfile = true }
    }

    private var route: ContentRoute {
        contentRoute(pagesEmpty: document.book.pages.isEmpty, isCreating: isCreating)
    }

    public var body: some View {
        Group {
            switch route {
            case .welcome:
                WelcomeView(onCreate: { isCreating = true },
                            onCreateFromFolder: {
                                startInFolderPicker = true
                                isCreating = true
                            },
                            onOpenProfile: { openProfile() })
            case .setup:
                NewBookSetupView(document: document, providers: session.providers,
                                 startInFolderPicker: startInFolderPicker,
                                 onExitToWelcome: {
                                     startInFolderPicker = false
                                     isCreating = false
                                 })
            case .browser:
                BookBrowserView(document: document, imageStore: session.imageStore,
                                editor: session.editor, exportModel: session.exportModel)
            }
        }
        // The export flow's book step reads the balance and buys.
        .environment(session.credits)
        // The book step, the iOS Book menu and the Mac app menu open it.
        .environment(\.openProfile, openProfile)
        .focusedSceneValue(\.openProfile, openProfile)
        .sheet(isPresented: $showsProfile) {
            // "This book" only while a book is open.
            ProfileView(credits: session.credits, book: route == .browser ? session.exportModel : nil)
        }
        .focusRingsOnlyForKeyboard()
        #if os(macOS) && DEBUG
        .background(ScreenshotWindowConfigurator())
        #endif
    }
}
