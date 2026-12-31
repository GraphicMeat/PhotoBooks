import Credits
import Foundation
import PhotoBookCore
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension UTType {
    /// The `.photobookGraphicMeat` document package, declared in the app's
    /// Info.plist (UTExportedTypeDeclarations) as conforming to
    /// com.apple.package.
    public static let photoBook = UTType(exportedAs: "com.graphicMeat.PhotoBooks.book")
}

/// Errors surfaced to the user when a `.photobook` package cannot be opened.
enum BookDocumentError: LocalizedError {
    case packageMissingBookJSON
    case corruptWithoutUsableBackup
    case unsupportedSchemaVersion(Int)

    var errorDescription: String? {
        switch self {
        case .packageMissingBookJSON:
            return "This file is not a complete PhotoBooks book (book.json is missing)."
        case .corruptWithoutUsableBackup:
            return "This book's data is damaged and its built-in backup could not be read either."
        case .unsupportedSchemaVersion(let version):
            return "This book was saved by a newer version of PhotoBooks (format \(version); this version reads up to \(Book.currentSchemaVersion)). Update PhotoBooks to open it."
        }
    }
}

/// What a save writes: the book and its unlock receipts, as values.
public struct BookSnapshot: Sendable {
    public var book: Book
    public var unlocks: UnlockFile
    /// The original bytes of an `unlock.json` newer than this version
    /// writes, kept so a save never rewrites or drops it.
    public var newerUnlockFile: Data?

    public init(book: Book, unlocks: UnlockFile, newerUnlockFile: Data? = nil) {
        self.book = book
        self.unlocks = unlocks
        self.newerUnlockFile = newerUnlockFile
    }
}

/// The `.photobook` document: a package wrapping `book.json` (canonical,
/// `BookSerializer`-encoded), a `thumbnails/` cache directory (preserved
/// across saves, never interpreted here), one `book.json.backup`
/// generation (the previously saved `book.json`, used for corruption
/// recovery), and `unlock.json` (the book's unlock receipts, written only
/// when there are any).
///
/// Concurrency: `ReferenceFileDocument` requires `Sendable`. The invariant
/// making `@unchecked` sound: `book` and `unlocks` are only read/written on
/// the main actor (SwiftUI document UI, `mutate`, `addUnlock`); the
/// background save path receives an immutable `BookSnapshot` VALUE via
/// `snapshot(contentType:)` and never touches the reference again.
public final class BookDocument: ReferenceFileDocument, @unchecked Sendable {
    public typealias Snapshot = BookSnapshot

    public static var readableContentTypes: [UTType] { [.photoBook] }

    @Published public internal(set) var book: Book {
        didSet { refSnapshot.withLock { $0 = Self.refsByID(of: book) } }
    }

    /// Thread-safe snapshot of `book.photoLibrary` keyed by ID. This is what
    /// `AppImageStore`'s `refProvider` closure reads: image loads resolve on
    /// whatever executor the store runs on, so they must not touch the
    /// main-actor `book` property directly.
    private let refSnapshot = Mutex<[PhotoID: PhotoRef]>([:])

    public var refsByID: [PhotoID: PhotoRef] {
        refSnapshot.withLock { $0 }
    }

    private static func refsByID(of book: Book) -> [PhotoID: PhotoRef] {
        Dictionary(book.photoLibrary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The book's unlock receipts. Kept outside `book`, so undo never
    /// removes them and `book.json` stays the same with or without them.
    @Published public private(set) var unlocks: UnlockFile

    /// The original `unlock.json` when the book was opened with a version
    /// newer than 1, readable or not. Written back unchanged on every save.
    private var newerUnlockFile: Data?

    public init(book: Book, unlocks: UnlockFile = UnlockFile()) {
        self.book = book
        self.unlocks = unlocks
        refSnapshot.withLock { $0 = Self.refsByID(of: book) }
    }

    public convenience init() {
        self.init(book: Book(title: "Untitled", presetID: PresetLibrary.all()[0].id, style: .standard))
    }

    public convenience init(configuration: ReadConfiguration) throws {
        try self.init(package: configuration.file)
    }

    convenience init(package: FileWrapper) throws {
        self.init(book: try Self.book(fromPackage: package), unlocks: Self.unlocks(fromPackage: package))
        newerUnlockFile = Self.newerUnlockFile(fromPackage: package)
    }

    public func snapshot(contentType: UTType) throws -> BookSnapshot {
        BookSnapshot(book: book, unlocks: unlocks, newerUnlockFile: newerUnlockFile)
    }

    public func fileWrapper(snapshot: BookSnapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        try Self.makePackage(snapshot: snapshot, existing: configuration.existingFile)
    }

    // MARK: - Mutation + undo

    /// THE single mutation funnel: every model edit (Plan 5 builds all
    /// editing on this) goes through here so that undo is uniform —
    /// the inverse is a whole-`Book` snapshot, and redo falls out of
    /// `registerUndo` re-registering during undo.
    @MainActor
    public func mutate(_ transform: (inout Book) -> Void, undoManager: UndoManager?) {
        let previous = book
        var updated = book
        transform(&updated)
        guard updated != previous else { return }
        book = updated
        undoManager?.registerUndo(withTarget: self) { document in
            document.mutate({ $0 = previous }, undoManager: undoManager)
        }
    }

    /// Sets the setup flow's finished book. Marks the document as changed
    /// but leaves no Undo step: undoing it would empty the book and send the
    /// user back to the choose photos page.
    @MainActor
    public func create(_ newBook: Book, undoManager: UndoManager?) {
        book = newBook
        markChangedWithoutUndoStep(undoManager)
    }

    // MARK: - Unlock receipts

    /// Never handed to callers: `markChangedWithoutUndoStep` registers its
    /// undo action on this token only to mark the document as changed, then
    /// removes it.
    private final class UnlockChangeToken: Sendable {}
    private let unlockChangeToken = UnlockChangeToken()

    /// The one-shot observer that clears the token's undo action once the
    /// event's undo group has closed. The observer removes itself; the box
    /// lets it do so even after the document is gone.
    private final class UnlockUndoCleanup: @unchecked Sendable {
        var observation: NSObjectProtocol?
        weak var undoManager: UndoManager?

        func cancel() {
            if let observation { NotificationCenter.default.removeObserver(observation) }
            observation = nil
        }
    }
    private var unlockUndoCleanup: UnlockUndoCleanup?

    /// True while an unlock's undo action waits for its event to end.
    var isWaitingToClearUnlockUndo: Bool { unlockUndoCleanup != nil }

    deinit {
        unlockUndoCleanup?.cancel()
    }

    /// Adds a receipt, ignoring one that is already present. Marks the
    /// document as changed without leaving an Undo step. Like any newly
    /// registered undo action, it clears the Redo stack; that is accepted.
    /// With a nil undo manager, as with `mutate`, the document is not marked
    /// as changed, but the receipt is in the next save's snapshot.
    ///
    /// A book opened with a newer `unlock.json` keeps that file unchanged,
    /// so a receipt added here is not written into the book; the
    /// Application Support archive holds it.
    @MainActor
    public func addUnlock(_ record: UnlockRecord, undoManager: UndoManager?) {
        guard !unlocks.records.contains(record) else { return }
        unlocks.records.append(record)
        markChangedWithoutUndoStep(undoManager)
    }

    /// A no-op action is registered on a private token, which marks the
    /// change when its undo group closes, and is removed after that close.
    /// Removed while its group is still open, it would leave an empty
    /// group: an Undo press that does nothing.
    /// - Grouping by event (the app): removed by a one-shot observer of the
    ///   top-level group's close at the end of the event.
    /// - Otherwise: the action gets a group of its own when none is open,
    ///   and is removed right after that group closes.
    @MainActor
    private func markChangedWithoutUndoStep(_ undoManager: UndoManager?) {
        guard let undoManager else { return }
        if undoManager.groupsByEvent {
            undoManager.registerUndo(withTarget: unlockChangeToken) { _ in }
            clearUnlockUndoWhenEventEnds(in: undoManager)
            return
        }
        let ownsGroup = undoManager.groupingLevel == 0
        if ownsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: unlockChangeToken) { _ in }
        if ownsGroup { undoManager.endUndoGrouping() }
        undoManager.removeAllActions(withTarget: unlockChangeToken)
    }

    @MainActor
    private func clearUnlockUndoWhenEventEnds(in undoManager: UndoManager) {
        if let pending = unlockUndoCleanup {
            if pending.undoManager === undoManager { return }
            pending.cancel()
            pending.undoManager?.removeAllActions(withTarget: unlockChangeToken)
        }
        let cleanup = UnlockUndoCleanup()
        cleanup.undoManager = undoManager
        let token = unlockChangeToken
        cleanup.observation = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidCloseUndoGroup, object: undoManager, queue: nil
        ) { [weak self, cleanup] notification in
            // A nested group closing is not the end of the event.
            guard let manager = notification.object as? UndoManager, manager.groupingLevel == 0 else { return }
            cleanup.cancel()
            manager.removeAllActions(withTarget: token)
            MainActor.assumeIsolated {
                if self?.unlockUndoCleanup === cleanup { self?.unlockUndoCleanup = nil }
            }
        }
        unlockUndoCleanup = cleanup
    }

    // MARK: - Package layout (static, unit-testable without a document)

    /// Decodes a book from a `.photobook` package wrapper. `book.json` is
    /// canonical; on `corruptData` the `book.json.backup` generation is
    /// tried before giving up. An unsupported (newer) schema version is NOT
    /// recovered from backup — it is reported, with a readable description,
    /// so the user knows to update the app.
    static func book(fromPackage package: FileWrapper) throws -> Book {
        guard let data = package.fileWrappers?["book.json"]?.regularFileContents else {
            throw BookDocumentError.packageMissingBookJSON
        }
        do {
            return try BookSerializer.decode(data)
        } catch BookSerializerError.corruptData {
            guard let backupData = package.fileWrappers?["book.json.backup"]?.regularFileContents
            else { throw BookDocumentError.corruptWithoutUsableBackup }
            do {
                return try BookSerializer.decode(backupData)
            } catch BookSerializerError.unsupportedSchemaVersion(let v) {
                throw BookDocumentError.unsupportedSchemaVersion(v)
            } catch {
                throw BookDocumentError.corruptWithoutUsableBackup
            }
        } catch BookSerializerError.unsupportedSchemaVersion(let version) {
            throw BookDocumentError.unsupportedSchemaVersion(version)
        }
    }

    /// Reads `unlock.json`. A missing or unreadable file gives no records:
    /// it never stops a book from opening. A newer file whose records this
    /// version cannot read keeps its version, so a save leaves it untouched.
    static func unlocks(fromPackage package: FileWrapper) -> UnlockFile {
        guard let data = package.fileWrappers?["unlock.json"]?.regularFileContents else { return UnlockFile() }
        if let file = try? JSONDecoder().decode(UnlockFile.self, from: data) { return file }
        if let header = try? JSONDecoder().decode(UnlockFileVersion.self, from: data), header.version > 1 {
            return UnlockFile(version: header.version, records: [])
        }
        return UnlockFile()
    }

    /// The bytes of an `unlock.json` whose version is newer than 1, or nil.
    static func newerUnlockFile(fromPackage package: FileWrapper?) -> Data? {
        guard let data = package?.fileWrappers?["unlock.json"]?.regularFileContents,
              let header = try? JSONDecoder().decode(UnlockFileVersion.self, from: data),
              header.version > 1
        else { return nil }
        return data
    }

    private struct UnlockFileVersion: Decodable {
        let version: Int
    }

    static func makePackage(snapshot: BookSnapshot, existing: FileWrapper?) throws -> FileWrapper {
        try makePackage(book: snapshot.book, unlocks: snapshot.unlocks,
                        newerUnlockFile: snapshot.newerUnlockFile, existing: existing)
    }

    /// Builds the package wrapper for a save: fresh `book.json`, the
    /// previous save's `book.json` carried over as `book.json.backup`
    /// (one generation), the existing `thumbnails/` directory passed
    /// through untouched (created empty on first save), `unlock.json`, and
    /// any other file already in the package, as it is.
    ///
    /// `unlock.json`:
    /// - A newer file (`newerUnlockFile`) is written unchanged, even with
    ///   records added since; a newer file already on disk wins over it.
    /// - Otherwise records are written as version 1 with sorted keys.
    /// - No records: the file on disk, if any, is kept as it is (a corrupt
    ///   one included). Without one on disk (Save As or Duplicate of a book
    ///   whose file was corrupt) no file is written.
    static func makePackage(book: Book, unlocks: UnlockFile, newerUnlockFile: Data? = nil,
                            existing: FileWrapper?) throws -> FileWrapper {
        let package = FileWrapper(directoryWithFileWrappers: [:])

        let bookWrapper = FileWrapper(regularFileWithContents: try BookSerializer.encode(book))
        bookWrapper.preferredFilename = "book.json"
        package.addFileWrapper(bookWrapper)

        if let previous = existing?.fileWrappers?["book.json"]?.regularFileContents {
            let backupWrapper = FileWrapper(regularFileWithContents: previous)
            backupWrapper.preferredFilename = "book.json.backup"
            package.addFileWrapper(backupWrapper)
        }

        if let thumbnails = existing?.fileWrappers?["thumbnails"] {
            package.addFileWrapper(thumbnails)
        } else {
            let thumbnails = FileWrapper(directoryWithFileWrappers: [:])
            thumbnails.preferredFilename = "thumbnails"
            package.addFileWrapper(thumbnails)
        }

        let existingUnlock = existing?.fileWrappers?["unlock.json"]
        if let existingUnlock, Self.newerUnlockFile(fromPackage: existing) != nil {
            carry(existingUnlock, named: "unlock.json", into: package)
        } else if let newerUnlockFile {
            let unlockWrapper = FileWrapper(regularFileWithContents: newerUnlockFile)
            unlockWrapper.preferredFilename = "unlock.json"
            package.addFileWrapper(unlockWrapper)
        } else if !unlocks.records.isEmpty, unlocks.version <= 1 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let unlockWrapper = FileWrapper(regularFileWithContents: try encoder.encode(unlocks))
            unlockWrapper.preferredFilename = "unlock.json"
            package.addFileWrapper(unlockWrapper)
        } else if unlocks.records.isEmpty, let existingUnlock {
            carry(existingUnlock, named: "unlock.json", into: package)
        }

        let known: Set<String> = ["book.json", "book.json.backup", "thumbnails", "unlock.json"]
        for (name, wrapper) in existing?.fileWrappers ?? [:] where !known.contains(name) {
            carry(wrapper, named: name, into: package)
        }

        return package
    }

    /// Adds a wrapper from the previous package under its existing name.
    /// `addFileWrapper` needs a preferred file name and raises without one.
    private static func carry(_ wrapper: FileWrapper, named name: String, into package: FileWrapper) {
        if wrapper.preferredFilename != name { wrapper.preferredFilename = name }
        package.addFileWrapper(wrapper)
    }
}
