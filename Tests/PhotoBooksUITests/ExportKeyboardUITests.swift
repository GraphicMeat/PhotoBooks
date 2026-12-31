import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// The export flow is an overlay over the editor, and the editor keeps a
/// hidden window-level Escape button. Escape must close the flow from the
/// check step and from the book step, and once the flow is closed the
/// editor's keyboard must work again without a click: the arrow keys move
/// the page selection, Escape clears a selected photo. While an editor
/// sheet is open, File > Export… is disabled, so the flow never opens behind
/// it, and text being edited there is kept.
///
/// `-creditsFakeServer YES`: the DEBUG in-memory credits server, so the book
/// step needs no network.
final class ExportKeyboardUITests: XCTestCase {
    private var folders: [URL] = []

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    /// Six plain fixture photos in the runner's own temporary folder (the
    /// UI-test runner is sandboxed read-only outside it).
    private func fixtureFolder() throws -> URL {
        let photos = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooksExportKeys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        folders.append(photos)
        for index in 0..<6 {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw NSError(domain: "fixtures", code: 1) }
            context.setFillColor(CGColor(srgbRed: 0.2 + 0.1 * CGFloat(index), green: 0.5, blue: 0.6, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
            let url = photos.appendingPathComponent("fixture-\(index).png")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
        return photos
    }

    @MainActor
    private func launch() throws -> XCUIApplication {
        let photos = try fixtureFolder()
        let app = XCUIApplication()
        app.launchArguments = [
            "-newBookFromFixtureFolder", photos.path,
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_IE",
            "-creditsFakeServer", "YES",
        ]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
        }
        let thumbnails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: thumbnails)
        waitForExpectations(timeout: 20)
        return app
    }

    @MainActor
    private func openExport(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuBars.menuItems
            .matching(NSPredicate(format: "title BEGINSWITH 'Export'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "File > Export… missing")
        item.click()
    }

    private func thumbnail(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        app.descendants(matching: .any)["page-thumbnail-\(index)"]
    }

    /// The sidebar row holding page `index`'s thumbnail.
    private func row(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        app.outlineRows.containing(.any, identifier: "page-thumbnail-\(index)").firstMatch
    }

    private func waitSelected(_ app: XCUIApplication, _ index: Int, _ message: String) {
        let selected = expectation(for: NSPredicate(format: "isSelected == true"),
                                   evaluatedWith: row(app, index))
        wait(for: [selected], timeout: 5)
        XCTAssertTrue(row(app, index).isSelected, message)
    }

    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testEscapeClosesTheFlowAndTheEditorKeepsTheKeyboard() throws {
        let app = try launch()
        let check = app.buttons["preflight-continue"]
        let bookStep = app.descendants(matching: .any)["export-book-step"]

        // Before the export: the arrow keys move the sidebar selection.
        thumbnail(app, 1).click()
        waitSelected(app, 1, "Clicking page 1 did not select it")
        app.typeKey(.downArrow, modifierFlags: [])
        waitSelected(app, 2, "Down arrow did not move to page 2 before the export")
        app.typeKey(.upArrow, modifierFlags: [])
        waitSelected(app, 1, "Up arrow did not move back to page 1 before the export")

        // Escape on the check step closes the flow; the arrows still work.
        openExport(app)
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step did not open")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(check.waitForNonExistence(timeout: 5), "Escape did not close the check step")
        app.typeKey(.downArrow, modifierFlags: [])
        waitSelected(app, 2, "Down arrow did not work after Escape on the check step")
        attachScreenshot(app, "after-check-step-escape")

        // Escape on the book step closes the flow; the arrows still work.
        openExport(app)
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step did not open")
        check.click()
        XCTAssertTrue(bookStep.waitForExistence(timeout: 10), "The book step did not open")
        attachScreenshot(app, "book-step")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(bookStep.waitForNonExistence(timeout: 5), "Escape did not close the book step")
        app.typeKey(.upArrow, modifierFlags: [])
        waitSelected(app, 1, "Up arrow did not work after Escape on the book step")

        // The editor's own Escape: a selected photo's actions hide.
        let photos = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'slot-photo-'"))
        let actions = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'photo-action-replace'")).firstMatch
        photos.element(boundBy: 0).click()
        XCTAssertTrue(actions.waitForExistence(timeout: 5), "Selecting a photo did not show its actions")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5), "Escape did not clear the photo before the export")
        photos.element(boundBy: 0).click()
        XCTAssertTrue(actions.waitForExistence(timeout: 5), "Selecting a photo did not show its actions")
        openExport(app)
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step did not open")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(check.waitForNonExistence(timeout: 5),
                      "The first Escape went to the editor, not the flow")
        XCTAssertTrue(actions.exists, "Closing the flow cleared the photo selection")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5), "Escape did not clear the photo after the export")

        app.terminate()
    }

    /// The sheet of the book's title is open with text typed: File > Export… is disabled,
    /// so the flow cannot open behind the sheet. The text stays, Done
    /// commits it, and Export… is enabled again once the sheet is closed.
    @MainActor
    func testExportIsDisabledWhileTheTextSheetIsOpen() throws {
        let app = try launch()
        let check = app.buttons["preflight-continue"]
        XCTAssertTrue(thumbnail(app, 0).waitForExistence(timeout: 10), "No pages")
        func openSheet() {
            app.descendants(matching: .any).matching(identifier: "toolbar-book-menu").firstMatch.click()
            app.menuItems["toolbar-rename-book"].click()
        }
        openSheet()
        var field = app.textFields["text-editor-field"]
        if !field.waitForExistence(timeout: 5) { field = app.textViews["text-editor-field"] }
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The text sheet did not open")
        field.click()
        app.typeKey(.rightArrow, modifierFlags: .command)
        field.typeText(" Kept words")

        app.menuBars.menuBarItems["File"].click()
        let export = app.menuBars.menuItems
            .matching(NSPredicate(format: "title BEGINSWITH 'Export'")).firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5), "File > Export… missing")
        attachScreenshot(app, "file-menu-over-text-sheet")
        XCTAssertFalse(export.isEnabled, "File > Export… is enabled while the text sheet is open")
        if export.isEnabled { export.click() } else { app.typeKey(.escape, modifierFlags: []) }
        XCTAssertFalse(check.waitForExistence(timeout: 3), "The export flow opened behind the text sheet")
        XCTAssertTrue(field.exists, "The text sheet closed")
        XCTAssertTrue((field.value as? String ?? "").hasSuffix(" Kept words"),
                      "The typed text was lost: \(String(describing: field.value))")
        // "Books and Purchases…" in the app menu: not queued behind the sheet.
        app.menuBars.menuBarItems.element(boundBy: 1).click()
        let profile = app.menuBars.menuItems["Books and Purchases…"]
        XCTAssertTrue(profile.waitForExistence(timeout: 5), "Books and Purchases… missing")
        XCTAssertFalse(profile.isEnabled, "Books and Purchases… is enabled while the text sheet is open")
        if profile.isEnabled { profile.click() } else { app.typeKey(.escape, modifierFlags: []) }

        app.buttons["text-editor-done"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Done did not close the text sheet")
        // Done committed it: the sheet opens on the edited title.
        openSheet()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The text sheet did not open again")
        XCTAssertTrue((field.value as? String ?? "").hasSuffix(" Kept words"),
                      "The edited text was not committed: \(String(describing: field.value))")
        app.buttons["text-editor-cancel"].click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Cancel did not close the text sheet")
        XCTAssertFalse(app.buttons["profile-done"].waitForExistence(timeout: 2),
                       "Books and Purchases opened by itself after the text sheet closed")

        // Enabled again without the sheet.
        app.menuBars.menuBarItems["File"].click()
        XCTAssertTrue(export.waitForExistence(timeout: 5), "File > Export… missing")
        XCTAssertTrue(export.isEnabled, "File > Export… stays disabled after the text sheet closed")
        export.click()
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step did not open")
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
    }

    /// File > Export… while typing on the page: the last words are in the
    /// book that is exported.
    @MainActor
    func testExportEndsTypingAndKeepsTheText() throws {
        let app = try launch()
        let check = app.buttons["preflight-continue"]
        thumbnail(app, 0).click()
        let texts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'slot-text-'"))
        XCTAssertTrue(texts.firstMatch.waitForExistence(timeout: 10), "The cover has no text")
        texts.firstMatch.doubleClick()
        let field = app.textViews["text-editor-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Typing did not start")
        app.typeKey(.downArrow, modifierFlags: .command)
        field.typeText(" Kept words")

        app.menuBars.menuBarItems["File"].click()
        let export = app.menuBars.menuItems
            .matching(NSPredicate(format: "title BEGINSWITH 'Export'")).firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 5), "File > Export… missing")
        export.click()
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step did not open")
        XCTAssertFalse(field.exists, "Typing goes on behind the export")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(check.waitForNonExistence(timeout: 5), "Escape did not close the export flow")
        texts.firstMatch.doubleClick()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Typing did not start again")
        XCTAssertTrue((field.value as? String ?? "").hasSuffix(" Kept words"),
                      "The typed text was lost: \(String(describing: field.value))")
        app.typeKey(.escape, modifierFlags: [])
        app.terminate()
    }
}
