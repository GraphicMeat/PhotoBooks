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

    public init(book: Book, unlocks: UnlockFile) {
        self.book = book
        self.unlocks = unlocks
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
    }

    public func snapshot(contentType: UTType) throws -> BookSnapshot {
        BookSnapshot(book: book, unlocks: unlocks)
    }

    public func fileWrapper(snapshot: BookSnapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        try Self.makePackage(book: snapshot.book, unlocks: snapshot.unlocks, existing: configuration.existingFile)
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

    // MARK: - Unlock receipts

    /// Never handed to callers: `addUnlock` registers its undo action on
    /// this token only to mark the document as changed, then removes it.
    private final class UnlockChangeToken {}
    private let unlockChangeToken = UnlockChangeToken()

    /// Adds a receipt, ignoring one that is already present. Marks the
    /// document as changed without leaving an Undo step.
    ///
    /// The no-op action is registered in a group of its own when no group
    /// is open, and removed after that group closes: closing the group is
    /// what marks the document as changed. Removed inside a group that has
    /// nothing else, the action would leave an empty group, an Undo press
    /// that does nothing.
    @MainActor
    public func addUnlock(_ record: UnlockRecord, undoManager: UndoManager?) {
        guard !unlocks.records.contains(record) else { return }
        unlocks.records.append(record)
        guard let undoManager else { return }
        let ownsGroup = undoManager.groupingLevel == 0
        if ownsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: unlockChangeToken) { _ in }
        if ownsGroup { undoManager.endUndoGrouping() }
        undoManager.removeAllActions(withTarget: unlockChangeToken)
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

    private struct UnlockFileVersion: Decodable {
        let version: Int
    }

    /// Builds the package wrapper for a save: fresh `book.json`, the
    /// previous save's `book.json` carried over as `book.json.backup`
    /// (one generation), the existing `thumbnails/` directory passed
    /// through untouched (created empty on first save), `unlock.json`, and
    /// any other file already in the package, as it is.
    ///
    /// `unlock.json`: a newer-version or (without records) unreadable file
    /// already on disk is kept byte for byte; otherwise the records are
    /// written with sorted keys, and no records means no file.
    static func makePackage(book: Book, unlocks: UnlockFile, existing: FileWrapper?) throws -> FileWrapper {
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

        if let existingUnlock = existing?.fileWrappers?["unlock.json"],
           unlocks.version > 1 || unlocks.records.isEmpty {
            carry(existingUnlock, named: "unlock.json", into: package)
        } else if !unlocks.records.isEmpty {
            // Written as version 1. That includes a newer-version file whose
            // original is not on disk (Save As without the old file): its
            // readable records are kept rather than dropped.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let current = UnlockFile(records: unlocks.records)
            let unlockWrapper = FileWrapper(regularFileWithContents: try encoder.encode(current))
            unlockWrapper.preferredFilename = "unlock.json"
            package.addFileWrapper(unlockWrapper)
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
