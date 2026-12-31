import Credits
import Foundation
import PhotoBookCore
import Synchronization
import Testing
@testable import ModelLayer
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@Suite struct BookDocumentTests {

    private func sampleBook(title: String = "Doc Test") -> Book {
        var book = Book(title: title, presetID: "blurb-small-square", style: .standard)
        book.photoLibrary = [
            PhotoRef(id: PhotoID(rawValue: "p1"), source: .file(bookmark: Data([0x01])),
                     pixelWidth: 4032, pixelHeight: 3024)
        ]
        book.pages = [
            Page(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
                 role: .cover, origin: .template(id: "cover-hero"),
                 photoSlots: [PhotoSlot(id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
                                        frame: .full, photoID: PhotoID(rawValue: "p1"))])
        ]
        return book
    }

    // MARK: Package round trip

    @Test func firstSavePackageHasBookJSONAndEmptyThumbnails() throws {
        let book = sampleBook()
        let package = try BookDocument.makePackage(book: book, unlocks: UnlockFile(), existing: nil)
        #expect(package.isDirectory)
        let children = package.fileWrappers ?? [:]
        #expect(Set(children.keys) == ["book.json", "thumbnails"])
        #expect(children["thumbnails"]?.isDirectory == true)
        let decoded = try BookDocument.book(fromPackage: package)
        #expect(decoded == book)
    }

    @Test func resavePreservesThumbnailsAndWritesBackup() throws {
        let first = sampleBook(title: "First")
        let firstPackage = try BookDocument.makePackage(book: first, unlocks: UnlockFile(), existing: nil)
        let firstEncoded = try BookSerializer.encode(first)

        // Simulate the app's thumbnail cache having written a file.
        let thumbData = Data([0xCA, 0xFE])
        let thumb = FileWrapper(regularFileWithContents: thumbData)
        thumb.preferredFilename = "p1-256.png"
        firstPackage.fileWrappers?["thumbnails"]?.addFileWrapper(thumb)

        var second = first
        second.title = "Second"
        let secondPackage = try BookDocument.makePackage(book: second, unlocks: UnlockFile(), existing: firstPackage)

        let children = secondPackage.fileWrappers ?? [:]
        #expect(Set(children.keys) == ["book.json", "book.json.backup", "thumbnails"])

        // Backup is byte-identical to the previous save's book.json.
        #expect(children["book.json.backup"]?.regularFileContents == firstEncoded)
        // Current book.json is the new content.
        #expect(try BookDocument.book(fromPackage: secondPackage) == second)
        // Thumbnails passed through untouched.
        let thumbs = children["thumbnails"]?.fileWrappers ?? [:]
        #expect(thumbs["p1-256.png"]?.regularFileContents == thumbData)
    }

    @Test func corruptBookJSONRecoversFromBackup() throws {
        let good = sampleBook(title: "Good")
        let bookWrapper = FileWrapper(regularFileWithContents: Data("not json {{{".utf8))
        bookWrapper.preferredFilename = "book.json"
        let backupWrapper = FileWrapper(regularFileWithContents: try BookSerializer.encode(good))
        backupWrapper.preferredFilename = "book.json.backup"
        let package = FileWrapper(directoryWithFileWrappers: [
            "book.json": bookWrapper,
            "book.json.backup": backupWrapper
        ])
        let recovered = try BookDocument.book(fromPackage: package)
        #expect(recovered == good)
    }

    @Test func corruptBookJSONWithoutBackupThrowsReadableError() {
        let bookWrapper = FileWrapper(regularFileWithContents: Data("not json {{{".utf8))
        let package = FileWrapper(directoryWithFileWrappers: ["book.json": bookWrapper])
        #expect(throws: BookDocumentError.self) {
            _ = try BookDocument.book(fromPackage: package)
        }
    }

    @Test func unsupportedSchemaVersionThrowsWithReadableDescription() throws {
        var future = sampleBook()
        future.schemaVersion = 99
        let bookWrapper = FileWrapper(regularFileWithContents: try BookSerializer.encode(future))
        let package = FileWrapper(directoryWithFileWrappers: ["book.json": bookWrapper])
        do {
            _ = try BookDocument.book(fromPackage: package)
            Issue.record("Expected unsupportedSchemaVersion to throw")
        } catch let error as BookDocumentError {
            guard case .unsupportedSchemaVersion(99) = error else {
                Issue.record("Expected .unsupportedSchemaVersion(99), got \(error)")
                return
            }
            let description = error.localizedDescription
            #expect(description.contains("99"))
            #expect(description.contains("newer version"))
        } catch {
            Issue.record("Expected BookDocumentError, got \(error)")
        }
    }

    @Test func packageWithoutBookJSONThrows() {
        let package = FileWrapper(directoryWithFileWrappers: [:])
        #expect(throws: BookDocumentError.self) {
            _ = try BookDocument.book(fromPackage: package)
        }
    }

    @Test func corruptBookJSONWithUnsupportedSchemaBackupThrowsSchemaError() throws {
        // Corrupt primary book.json; backup contains a future schema version (99).
        // The recovery path must surface .unsupportedSchemaVersion, not the
        // generic .corruptWithoutUsableBackup error.
        let corruptWrapper = FileWrapper(regularFileWithContents: Data("not json {{{".utf8))
        corruptWrapper.preferredFilename = "book.json"

        // Build a raw JSON payload that looks valid enough for schemaVersion
        // probing but has schemaVersion = 99 so BookSerializer rejects it.
        let futureJSONString = "{\"schemaVersion\":99,\"title\":\"Future\",\"presetID\":\"x\",\"style\":{\"backgroundColorHex\":\"#ffffff\",\"defaultFontName\":\"Helvetica\"},\"photoLibrary\":[],\"pages\":[]}"
        let futureJSON = Data(futureJSONString.utf8)
        let backupWrapper = FileWrapper(regularFileWithContents: futureJSON)
        backupWrapper.preferredFilename = "book.json.backup"

        let package = FileWrapper(directoryWithFileWrappers: [
            "book.json": corruptWrapper,
            "book.json.backup": backupWrapper
        ])

        do {
            _ = try BookDocument.book(fromPackage: package)
            Issue.record("Expected unsupportedSchemaVersion to throw")
        } catch let error as BookDocumentError {
            guard case .unsupportedSchemaVersion(99) = error else {
                Issue.record("Expected .unsupportedSchemaVersion(99), got \(error)")
                return
            }
            #expect(error.localizedDescription.contains("99"))
        } catch {
            Issue.record("Expected BookDocumentError, got \(error)")
        }
    }

    // MARK: mutate + undo

    @MainActor
    @Test func mutateAppliesChangeAndRegistersInverseUndo() {
        let document = BookDocument(book: sampleBook(title: "Original"))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        undoManager.endUndoGrouping()

        #expect(document.book.title == "Edited")
        #expect(undoManager.canUndo)

        undoManager.undo()
        #expect(document.book.title == "Original")
        #expect(undoManager.canRedo)

        undoManager.redo()
        #expect(document.book.title == "Edited")
    }

    @MainActor
    @Test func refsByIDTracksBookMutations() {
        let document = BookDocument(book: sampleBook())
        #expect(document.refsByID[PhotoID(rawValue: "p1")]?.pixelWidth == 4032)
        document.mutate({ book in
            book.photoLibrary.append(PhotoRef(id: PhotoID(rawValue: "p2"),
                                              source: .file(bookmark: Data()),
                                              pixelWidth: 100, pixelHeight: 100))
        }, undoManager: nil)
        #expect(document.refsByID.count == 2)
        #expect(document.refsByID[PhotoID(rawValue: "p2")] != nil)
    }

    @MainActor
    @Test func noOpMutationRegistersNoUndo() {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        // No grouping here on purpose: an explicitly opened-and-closed EMPTY
        // group itself counts as an undoable item, which would mask the bug
        // this test guards against (no-op edits polluting the undo stack).
        document.mutate({ _ in }, undoManager: undoManager)
        #expect(!undoManager.canUndo)
    }

    // MARK: Unlock receipts

    private func record(_ receipt: String, photo: String = "p1") -> UnlockRecord {
        UnlockRecord(receipt: receipt,
                     baseline: [PhotoFingerprint(id: photo, capturedAt: 1_700_000_000_000, width: 4032, height: 3024)])
    }

    /// Adds a record with no undo group open. `groupsByEvent` is off in
    /// these tests, so registering outside a group would raise: this also
    /// proves `addUnlock` opens its own group.
    @MainActor
    private func addUnlockOutsideGroup(_ record: UnlockRecord, to document: BookDocument, undoManager: UndoManager) {
        #expect(undoManager.groupingLevel == 0)
        document.addUnlock(record, undoManager: undoManager)
    }

    private func wrapper(_ data: Data, named name: String) -> FileWrapper {
        let file = FileWrapper(regularFileWithContents: data)
        file.preferredFilename = name
        return file
    }

    /// A package as an older save left it, with extra files added.
    private func package(book: Book, extra: [String: Data]) throws -> FileWrapper {
        let package = try BookDocument.makePackage(book: book, unlocks: UnlockFile(), existing: nil)
        for (name, data) in extra { package.addFileWrapper(wrapper(data, named: name)) }
        return package
    }

    // Keys out of order, spacing, and fields this version does not know:
    // any decode and re-encode changes these bytes.
    private let versionTwoBytes = Data("""
    { "version" : 2, "future" : { "a" : 1 },
      "records" : [ { "receipt" : "receipt-v2", "extra" : true,
        "baseline" : [ { "width" : 4032, "id" : "p1", "height" : 3024, "capturedAt" : null } ] } ] }
    """.utf8)

    private let corruptBytes = Data("{ \"version\": 1, \"records\": [ not json".utf8)

    @MainActor
    @Test func unlocksSurviveSaveAndReopen() throws {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        addUnlockOutsideGroup(record("receipt-a"), to: document, undoManager: undoManager)
        addUnlockOutsideGroup(record("receipt-b", photo: "p2"), to: document, undoManager: undoManager)

        let snapshot = try document.snapshot(contentType: .photoBook)
        #expect(snapshot.unlocks.records.map(\.receipt) == ["receipt-a", "receipt-b"])
        let saved = try BookDocument.makePackage(book: snapshot.book, unlocks: snapshot.unlocks, existing: nil)
        #expect(saved.fileWrappers?["unlock.json"] != nil)

        let reopened = try BookDocument(package: saved)
        #expect(reopened.book == document.book)
        #expect(reopened.unlocks == document.unlocks)
    }

    @Test func bookJSONBytesAreTheSameWithAndWithoutRecords() throws {
        let book = sampleBook()
        let without = try BookDocument.makePackage(book: book, unlocks: UnlockFile(), existing: nil)
        let with = try BookDocument.makePackage(book: book, unlocks: UnlockFile(records: [record("r")]), existing: nil)
        let plain = try #require(without.fileWrappers?["book.json"]?.regularFileContents)
        #expect(with.fileWrappers?["book.json"]?.regularFileContents == plain)
        #expect(plain == (try BookSerializer.encode(book)))
    }

    @Test func noRecordsWritesNoUnlockFile() throws {
        let package = try BookDocument.makePackage(book: sampleBook(), unlocks: UnlockFile(), existing: nil)
        #expect(package.fileWrappers?["unlock.json"] == nil)
    }

    @Test func savingTwiceGivesTheSameUnlockBytes() throws {
        let unlocks = UnlockFile(records: [record("receipt-a"), record("receipt-b", photo: "p2")])
        let first = try BookDocument.makePackage(book: sampleBook(), unlocks: unlocks, existing: nil)
        let second = try BookDocument.makePackage(book: sampleBook(), unlocks: unlocks, existing: first)
        let firstBytes = try #require(first.fileWrappers?["unlock.json"]?.regularFileContents)
        #expect(second.fileWrappers?["unlock.json"]?.regularFileContents == firstBytes)
    }

    @Test func corruptUnlockFileOpensWithNoRecordsAndIsKeptUntilARecordIsAdded() throws {
        let book = sampleBook()
        let opened = try package(book: book, extra: ["unlock.json": corruptBytes])
        let document = try BookDocument(package: opened)
        #expect(document.book == book)
        #expect(document.unlocks.records.isEmpty)

        let resaved = try BookDocument.makePackage(book: book, unlocks: document.unlocks, existing: opened)
        #expect(resaved.fileWrappers?["unlock.json"]?.regularFileContents == corruptBytes)

        let withRecord = try BookDocument.makePackage(book: book, unlocks: UnlockFile(records: [record("r")]),
                                                      existing: resaved)
        let bytes = try #require(withRecord.fileWrappers?["unlock.json"]?.regularFileContents)
        #expect(try JSONDecoder().decode(UnlockFile.self, from: bytes) == UnlockFile(records: [record("r")]))
    }

    @MainActor
    @Test func newerUnlockFileIsWrittenBackByteForByte() throws {
        let book = sampleBook()
        let opened = try package(book: book, extra: ["unlock.json": versionTwoBytes])
        let document = try BookDocument(package: opened)
        #expect(document.unlocks.version == 2)
        #expect(document.unlocks.records.map(\.receipt) == ["receipt-v2"])

        let resaved = try BookDocument.makePackage(book: book, unlocks: document.unlocks, existing: opened)
        #expect(resaved.fileWrappers?["unlock.json"]?.regularFileContents == versionTwoBytes)

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        addUnlockOutsideGroup(record("receipt-new"), to: document, undoManager: undoManager)
        #expect(document.unlocks.records.map(\.receipt) == ["receipt-v2", "receipt-new"])
        let snapshot = try document.snapshot(contentType: .photoBook)
        let afterAdd = try BookDocument.makePackage(book: snapshot.book, unlocks: snapshot.unlocks, existing: resaved)
        #expect(afterAdd.fileWrappers?["unlock.json"]?.regularFileContents == versionTwoBytes)
    }

    /// A newer file whose records this version cannot decode at all is
    /// still a newer file: it is kept, not replaced as if corrupt.
    @MainActor
    @Test func newerUnlockFileWithUnreadableRecordsIsKeptByteForByte() throws {
        let book = sampleBook()
        let bytes = Data("""
        { "version": 3, "records": { "shape": "unknown to version 1" } }
        """.utf8)
        let opened = try package(book: book, extra: ["unlock.json": bytes])
        let document = try BookDocument(package: opened)
        #expect(document.unlocks.version == 3)
        #expect(document.unlocks.records.isEmpty)

        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        addUnlockOutsideGroup(record("receipt-new"), to: document, undoManager: undoManager)
        let snapshot = try document.snapshot(contentType: .photoBook)
        let saved = try BookDocument.makePackage(book: snapshot.book, unlocks: snapshot.unlocks, existing: opened)
        #expect(saved.fileWrappers?["unlock.json"]?.regularFileContents == bytes)
    }

    /// Saves the document the way `fileWrapper(snapshot:configuration:)`
    /// does. `existing: nil` is Save As or Duplicate without the old file.
    @MainActor
    private func save(_ document: BookDocument, existing: FileWrapper?) throws -> FileWrapper {
        try BookDocument.makePackage(snapshot: document.snapshot(contentType: .photoBook), existing: existing)
    }

    private let unreadableVersionThreeBytes = Data("""
    { "version": 3, "records": { "shape": "unknown to version 1" } }
    """.utf8)

    @MainActor
    @Test func newerUnreadableUnlockFileSurvivesSaveWithoutTheOriginal() throws {
        let document = try BookDocument(package: package(book: sampleBook(),
                                                         extra: ["unlock.json": unreadableVersionThreeBytes]))
        let saved = try save(document, existing: nil)
        #expect(saved.fileWrappers?["unlock.json"]?.regularFileContents == unreadableVersionThreeBytes)
    }

    @MainActor
    @Test func newerReadableUnlockFileSurvivesSaveWithoutTheOriginal() throws {
        let document = try BookDocument(package: package(book: sampleBook(), extra: ["unlock.json": versionTwoBytes]))
        let saved = try save(document, existing: nil)
        #expect(saved.fileWrappers?["unlock.json"]?.regularFileContents == versionTwoBytes)
    }

    @MainActor
    @Test func newerUnlockFileSurvivesSaveWithoutTheOriginalAfterAddUnlock() throws {
        for bytes in [versionTwoBytes, unreadableVersionThreeBytes] {
            let document = try BookDocument(package: package(book: sampleBook(), extra: ["unlock.json": bytes]))
            let undoManager = UndoManager()
            undoManager.groupsByEvent = false
            addUnlockOutsideGroup(record("receipt-new"), to: document, undoManager: undoManager)
            let saved = try save(document, existing: nil)
            #expect(saved.fileWrappers?["unlock.json"]?.regularFileContents == bytes)
        }
    }

    /// No readable version: nothing to keep once the original is not there.
    @MainActor
    @Test func corruptUnlockFileIsNotWrittenWithoutTheOriginal() throws {
        let document = try BookDocument(package: package(book: sampleBook(), extra: ["unlock.json": corruptBytes]))
        let saved = try save(document, existing: nil)
        #expect(saved.fileWrappers?["unlock.json"] == nil)
    }

    @MainActor
    @Test func addUnlockWithoutAnUndoManagerStillReachesTheNextSave() throws {
        let document = BookDocument(book: sampleBook())
        document.addUnlock(record("r"), undoManager: nil)
        #expect(try document.snapshot(contentType: .photoBook).unlocks.records == [record("r")])
        let reopened = try BookDocument(package: save(document, existing: nil))
        #expect(reopened.unlocks.records == [record("r")])
    }

    @Test func unknownPackageFilesAreCarriedOver() throws {
        let book = sampleBook()
        let stray = Data("from a newer app".utf8)
        let opened = try package(book: book, extra: ["future.dat": stray])
        let resaved = try BookDocument.makePackage(book: book, unlocks: UnlockFile(records: [record("r")]),
                                                   existing: opened)
        #expect(resaved.fileWrappers?["future.dat"]?.regularFileContents == stray)
        #expect(Set(resaved.fileWrappers?.keys.map { $0 } ?? [])
                == ["book.json", "book.json.backup", "thumbnails", "unlock.json", "future.dat"])
    }

    @MainActor
    @Test func addUnlockIgnoresARecordAlreadyPresent() {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        addUnlockOutsideGroup(record("receipt-b", photo: "p2"), to: document, undoManager: undoManager)
        addUnlockOutsideGroup(record("receipt-a"), to: document, undoManager: undoManager)
        addUnlockOutsideGroup(record("receipt-b", photo: "p2"), to: document, undoManager: undoManager)
        #expect(document.unlocks.records.map(\.receipt) == ["receipt-b", "receipt-a"])
    }

    @MainActor
    @Test func undoingAnEarlierEditKeepsTheRecord() {
        let document = BookDocument(book: sampleBook(title: "Original"))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        undoManager.endUndoGrouping()
        let canUndoBefore = undoManager.canUndo

        addUnlockOutsideGroup(record("r"), to: document, undoManager: undoManager)
        #expect(undoManager.canUndo == canUndoBefore)

        // One Undo press reverts the edit, not an invisible unlock step.
        undoManager.undo()
        #expect(document.book.title == "Original")
        #expect(document.unlocks.records == [record("r")])
        #expect(!undoManager.canUndo)
    }

    @MainActor
    @Test func addUnlockInTheSameGroupAsAnEditKeepsTheRecordOnUndo() {
        let document = BookDocument(book: sampleBook(title: "Original"))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        document.addUnlock(record("r"), undoManager: undoManager)
        undoManager.endUndoGrouping()

        undoManager.undo()
        #expect(document.book.title == "Original")
        #expect(document.unlocks.records == [record("r")])
        #expect(!undoManager.canUndo)
        undoManager.redo()
        #expect(document.book.title == "Edited")
    }

    @MainActor
    @Test func addUnlockMarksAChangeWithoutAnUndoStep() {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let closedGroups = Mutex(0)
        let observer = NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidCloseUndoGroup, object: undoManager, queue: nil
        ) { _ in closedGroups.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        addUnlockOutsideGroup(record("r"), to: document, undoManager: undoManager)
        // Document classes mark a change when an undo group closes.
        #expect(closedGroups.withLock { $0 } == 1)
        #expect(document.unlocks.records == [record("r")])
        #expect(!undoManager.canUndo)
    }

    // MARK: Unlock receipts, with undo grouped by event (the app's mode)

    /// Lets the main run loop turn until the event's undo group has closed
    /// by itself, as it does at the end of an event in the app.
    @MainActor
    private func waitForEventGroupToClose(_ undoManager: UndoManager) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while undoManager.groupingLevel > 0 {
            try #require(ContinuousClock.now < deadline, "The event's undo group never closed")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    @Test func eventUnlockLeavesNoUndoStep() async throws {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        #expect(undoManager.groupsByEvent)
        document.addUnlock(record("r"), undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)
        #expect(document.unlocks.records == [record("r")])
        #expect(!undoManager.canUndo)
        #expect(!document.isWaitingToClearUnlockUndo)
    }

    @MainActor
    @Test func eventUnlockAfterAnEarlierEditLeavesOneUndoForTheEdit() async throws {
        let document = BookDocument(book: sampleBook(title: "Original"))
        let undoManager = UndoManager()
        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)
        document.addUnlock(record("r"), undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)

        undoManager.undo()
        #expect(document.book.title == "Original")
        #expect(!undoManager.canUndo)
        #expect(document.unlocks.records == [record("r")])
    }

    @MainActor
    @Test func eventUnlockInTheSameEventAsAnEditKeepsTheEditUndoable() async throws {
        let document = BookDocument(book: sampleBook(title: "Original"))
        let undoManager = UndoManager()
        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        document.addUnlock(record("r"), undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)

        undoManager.undo()
        #expect(document.book.title == "Original")
        #expect(!undoManager.canUndo)
        #expect(document.unlocks.records == [record("r")])
    }

    @MainActor
    @Test func twoUnlocksInOneEventLeaveNoStepAndNoObserver() async throws {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        document.addUnlock(record("a"), undoManager: undoManager)
        document.addUnlock(record("b", photo: "p2"), undoManager: undoManager)
        #expect(document.isWaitingToClearUnlockUndo)
        try await waitForEventGroupToClose(undoManager)
        #expect(document.unlocks.records == [record("a"), record("b", photo: "p2")])
        #expect(!undoManager.canUndo)
        #expect(!document.isWaitingToClearUnlockUndo)
    }

    /// Document classes mark a change from this notification. Clearing the
    /// unlock's undo action inside it must not keep it from anyone else.
    @MainActor
    @Test func eventUnlockStillPostsTheCloseToOtherObservers() async throws {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        let before = Mutex(0)
        let after = Mutex(0)
        let center = NotificationCenter.default
        let first = center.addObserver(forName: .NSUndoManagerDidCloseUndoGroup, object: undoManager,
                                       queue: nil) { _ in before.withLock { $0 += 1 } }
        document.addUnlock(record("r"), undoManager: undoManager)
        let second = center.addObserver(forName: .NSUndoManagerDidCloseUndoGroup, object: undoManager,
                                        queue: nil) { _ in after.withLock { $0 += 1 } }
        defer { center.removeObserver(first); center.removeObserver(second) }
        try await waitForEventGroupToClose(undoManager)
        #expect(before.withLock { $0 } >= 1)
        #expect(after.withLock { $0 } >= 1)
        #expect(!undoManager.canUndo)
    }

    @MainActor
    @Test func documentClosedBeforeTheEventEndsLeavesNothingBehind() async throws {
        let undoManager = UndoManager()
        weak var closed: BookDocument?
        do {
            let document = BookDocument(book: sampleBook())
            document.addUnlock(record("r"), undoManager: undoManager)
            closed = document
        }
        #expect(closed == nil)
        try await waitForEventGroupToClose(undoManager)
    }

    @MainActor
    @Test func addUnlockLeavesNoUndoStep() {
        let document = BookDocument(book: sampleBook())
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        addUnlockOutsideGroup(record("r"), to: document, undoManager: undoManager)
        #expect(document.unlocks.records == [record("r")])
        #expect(!undoManager.canUndo)
    }

    // MARK: Creating the book

    /// The setup flow's result is the book's starting point: undo inside the
    /// book must never empty it, which would show the choose photos page.
    @MainActor
    @Test func undoStopsAtTheCreatedBook() async throws {
        let document = BookDocument()
        let undoManager = UndoManager()
        let created = sampleBook(title: "Created")
        document.create(created, undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)
        #expect(document.book == created)
        #expect(!undoManager.canUndo)

        document.mutate({ $0.title = "Edited" }, undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)
        undoManager.undo()
        #expect(document.book == created)
        #expect(!undoManager.canUndo)
        undoManager.redo()
        #expect(document.book.title == "Edited")
    }

    /// Without an undo step the new book must still count as unsaved.
    @MainActor
    @Test func creatingTheBookMarksTheSystemDocumentAsChanged() async throws {
        #if os(macOS)
        let system = NSDocument()
        #else
        let system = UIDocument(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).photobook"))
        #endif
        let undoManager = try #require(system.undoManager as UndoManager?)
        let document = BookDocument()
        document.create(sampleBook(), undoManager: undoManager)
        try await waitForEventGroupToClose(undoManager)
        #if os(macOS)
        #expect(system.isDocumentEdited)
        #else
        #expect(system.hasUnsavedChanges)
        #endif
        #expect(!undoManager.canUndo)
    }
}
