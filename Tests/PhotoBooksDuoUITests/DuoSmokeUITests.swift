import UIKit
import XCTest

/// iPhone Duo (foldable) UI tests. They run on any iOS simulator; on the Duo
/// `scripts/duo/duo-smoke.sh` drives the hinge from the host.
///
/// Host handshake (only when env `DUO_HOST_SYNC=1`, i.e.
/// `TEST_RUNNER_DUO_HOST_SYNC=1 xcodebuild test …`): the test writes
/// `duo-sync/ready-<name>` into this runner's tmp directory, containing the
/// hinge poses the host should visit (capturing each display), and blocks
/// until the host writes `duo-sync/done-<name>`. Without the host every
/// checkpoint is a no-op, so the assertions still run on a plain simulator.
final class DuoSmokeUITests: XCTestCase {

    private var app: XCUIApplication!
    private let sync = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("duo-sync", isDirectory: true)
    private var hostSync: Bool { ProcessInfo.processInfo.environment["DUO_HOST_SYNC"] == "1" }
    /// Folder of fixture images on the host (the simulator can read host paths).
    private var fixtures: String {
        ProcessInfo.processInfo.environment["DUO_FIXTURES"] ?? ""
    }

    /// App language for the run (`TEST_RUNNER_DUO_LANG=de`); empty = system.
    private var language: String {
        ProcessInfo.processInfo.environment["DUO_LANG"] ?? ""
    }

    override func setUp() {
        continueAfterFailure = false
        // A runner container can outlive a run; stale done-* files would let
        // every checkpoint pass without the host.
        try? FileManager.default.removeItem(at: sync)
    }

    /// A test that fails while folded would leave the next one on the outer
    /// display; every test starts and ends unfolded.
    override func tearDown() {
        if app != nil, UIDevice.current.userInterfaceIdiom == .phone { checkpoint("zz-teardown-\(name.filter(\.isLetter))", poses: "flat") }
        super.tearDown()
    }

    /// Launches with `arguments`, in `language` when one is set.
    private func launch(_ arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments = arguments
        if !language.isEmpty {
            app.launchArguments += ["-AppleLanguages", "(\(language))",
                                    "-AppleLocale", "\(language)_\(language.uppercased())"]
        }
        app.launch()
    }

    /// The window `element` lives in: the lit display's scene.
    private var windowFrame: CGRect { app.windows.firstMatch.frame }

    /// `element` sits fully on screen, without scrolling.
    private func assertOnScreen(_ id: String, above limit: CGFloat? = nil, _ message: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        let frame = waitFor(id, file: file, line: line).frame
        let bottom = limit ?? windowFrame.maxY
        XCTAssertTrue(frame.minY >= windowFrame.minY && frame.maxY <= bottom,
                      "\(message): \(id) at \(frame), visible to y=\(bottom)", file: file, line: line)
    }

    // MARK: Helpers

    /// Lets the host visit `poses` (capturing each) and waits until it has.
    private func checkpoint(_ name: String, poses: String = "closed half flat") {
        guard hostSync else { return }
        try? FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        let done = sync.appendingPathComponent("done-\(name)")
        try? poses.write(to: sync.appendingPathComponent("ready-\(name)"),
                         atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(240)
        while !FileManager.default.fileExists(atPath: done.path) {
            guard Date() < deadline else {
                XCTFail("Host never finished checkpoint \(name)")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    /// Kept even when the test passes.
    private func attachScreen() {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func waitFor(_ identifier: String, timeout: TimeInterval = 20,
                         file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let found = element(identifier)
        if !found.waitForExistence(timeout: timeout) {
            add(XCTAttachment(string: app.debugDescription))
            XCTFail("\(identifier) did not appear", file: file, line: line)
        }
        return found
    }

    private func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        waitFor(identifier, file: file, line: line).tap()
    }

    /// iOS `DocumentGroup` launches into the system document browser; create
    /// a new document from it (a relaunch may restore the last document
    /// instead, which the caller's own wait then finds).
    private func createDocumentFromBrowser(capture: Bool = false) {
        let create = app.buttons.matching(
            NSPredicate(format: "label IN[c] {'Create Document', 'Dokument erstellen', 'Créer un document'} OR identifier ==[c] 'Create Document'"))
            .firstMatch
        guard create.waitForExistence(timeout: 20) else {
            add(XCTAttachment(string: app.debugDescription))
            return
        }
        if capture { checkpoint("01-document-browser") }
        // The browser stays in the accessibility tree under the opened
        // document, so wait for document content rather than for the button
        // to vanish; retry once if the first tap landed while it settled.
        let content = app.descendants(matching: .any).matching(NSPredicate(format:
            "identifier IN {'welcome-create', 'source-photos', 'curation-use-all', 'toolbar-book-menu'}"))
            .firstMatch
        create.tap()
        if !content.waitForExistence(timeout: 15), create.isHittable {
            create.tap()
        }
    }

    private var isRegularLayout: Bool { element("page-thumbnail-0").exists }

    /// Regular-width editor chrome: one navigation bar holding one
    /// close-document button (not covered by Reorder), and no second
    /// file-name title row from the split view's own column bars.
    private func assertSingleDocumentBar(file: StaticString = #filePath, line: UInt = #line) {
        let closeButtons = app.buttons.matching(identifier: "BackButton")
        XCTAssertEqual(closeButtons.count, 1, "expected one close-document button", file: file, line: line)
        XCTAssertEqual(app.navigationBars.count, 1, "expected one navigation bar", file: file, line: line)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Untitled'")).firstMatch.exists,
                       "duplicate file-name title row", file: file, line: line)
        let close = closeButtons.firstMatch
        XCTAssertTrue(close.isHittable, "close-document button not tappable", file: file, line: line)
        let reorder = element("reorder-toggle")
        if reorder.exists {
            XCTAssertFalse(close.frame.intersects(reorder.frame),
                           "close-document button overlaps Reorder", file: file, line: line)
        }
        XCTAssertTrue(element("toolbar-export").isHittable,
                      "Export should be in the toolbar, not the overflow menu", file: file, line: line)
    }

    /// The export flow covers the editor; its toolbar must not stay usable.
    private func assertEditorToolbarInert(_ context: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        for id in ["tray-toggle", "toolbar-export", "reorder-toggle"] {
            let item = element(id)
            XCTAssertFalse(item.exists && item.isHittable,
                           "\(id) is still tappable during export (\(context))", file: file, line: line)
        }
    }

    // MARK: Tests

    /// Opens a generated fixture book and checks the editor shows its pages
    /// in whichever layout the current display gets.
    @MainActor
    func testNewBookFromFixtureFolderShowsPages() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        let pages = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'page-thumbnail-' OR identifier BEGINSWITH 'select-page-'"))
        expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: pages)
        waitForExpectations(timeout: 40)
    }

    @MainActor
    private func turn(to orientation: UIDeviceOrientation) {
        // Any new shape counts: an open Duo is not wider than tall when turned.
        let before = app.windows.firstMatch.frame.size
        XCUIDevice.shared.orientation = orientation
        let turned = expectation(for: NSPredicate { [app] _, _ in
            app!.windows.firstMatch.frame.size != before
        }, evaluatedWith: nil)
        wait(for: [turned], timeout: 10)
        Thread.sleep(forTimeInterval: 1.5)      // a wrong page shows only after the turn
    }

    /// The large page is the one that the text below it names.
    @MainActor
    private func assertShowsDesignPage(_ number: Int, file: StaticString = #filePath, line: UInt = #line) {
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(waitFor("setup-design-all").label.hasPrefix("\(number) "), "page \(number) is named", file: file, line: line)
        let pages = waitFor("setup-design-pages").frame, opening = waitFor("setup-design-opening-\(number - 1)").frame
        XCTAssertEqual(opening.midX, pages.midX, accuracy: pages.width / 4, "page \(number) shows", file: file, line: line)
    }

    /// A picked design opens as a full view: small pages and an overview jump
    /// to any page, Back returns to the designs, and the book starts from there.
    @MainActor
    func testDesignPagesOpenAsAView() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        launch(["-ScreenshotSetupFixtureFolder", fixtures])
        createDocumentFromBrowser()
        _ = waitFor("curation-use-all", timeout: 40)
        tap("curation-use-all")
        tap("setup-shape-square")
        tap("setup-shape-continue")
        _ = waitFor("setup-format-continue")
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'preset-' AND identifier != 'preset-custom'")).firstMatch.tap()
        tap("setup-format-continue")

        // A design with a font notice, so a phone has to scroll to all of it.
        let card = "setup-design-gala"
        for _ in 0..<30 where !element(card).exists || element(card).frame.midY > element("setup-design-picker").frame.maxY - 20 {
            let grid = element("setup-design-picker")
            grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let place = element(card).frame.midY
        tap(card)
        tap("setup-design-page-1")
        XCTAssertTrue(waitFor("setup-design-all").label.hasPrefix("2 "), "a small page opens that page")
        tap("setup-design-all")
        _ = waitFor("setup-design-overview")
        tap("setup-design-page-3")
        XCTAssertTrue(waitFor("setup-design-all").label.hasPrefix("4 "), "the overview opens the picked page")
        tap("setup-design-next")
        XCTAssertTrue(waitFor("setup-design-all").label.hasPrefix("5 "))

        tap("setup-back")
        XCTAssertEqual(waitFor(card).frame.midY, place, accuracy: 2, "Back returns to the same place in the designs")
        tap(card)

        // Turning the device keeps the page, also from the overview's last one.
        tap("setup-design-all")
        let small = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'setup-design-page-'"))
        element("setup-design-overview").swipeUp()
        small.element(boundBy: small.count - 1).tap()
        let last = Int(waitFor("setup-design-all").label.prefix { $0.isNumber }) ?? 0
        turn(to: .landscapeLeft)
        assertShowsDesignPage(last)
        tap("setup-design-back")
        assertShowsDesignPage(last - 1)
        turn(to: .portrait)
        assertShowsDesignPage(last - 1)

        tap("setup-create-book")
        // A phone keeps the Book menu under More.
        let editor = NSPredicate(format: "identifier IN {'toolbar-book-menu', 'reorder-toggle'}")
        XCTAssertTrue(app.descendants(matching: .any).matching(editor).firstMatch.waitForExistence(timeout: 60), "the book opens")
    }

    /// The phone's page list shows a photo across two pages once, named after both.
    @MainActor
    func testCompactListJoinsATwoPagePhoto() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        checkpoint("50-fold-before-launch", poses: "closed")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        let list = element("select-page-0")
        guard list.waitForExistence(timeout: 40) else {
            XCTAssertTrue(isRegularLayout, "the editor did not open")
            throw XCTSkip("the page list is for narrow displays")
        }
        let first = element("select-page-1")
        for _ in 0..<6 where !(first.exists && first.isHittable) { app.swipeUp(velocity: .slow) }
        first.tap()
        app.buttons.matching(NSPredicate(format: "identifier == 'toolbar-page-menu' OR label == 'Page'")).firstMatch.tap()
        let merge = app.buttons["Merge Facing Pages"].firstMatch
        XCTAssertTrue(merge.waitForExistence(timeout: 5))
        merge.tap()

        XCTAssertTrue(app.staticTexts["Page 1–2"].waitForExistence(timeout: 10), "both pages share a row")
        XCTAssertFalse(element("select-page-2").exists, "the right page has no row of its own")
        // On the short folded display the merge leaves the button under the
        // status bar, where a tap scrolls the list to its top instead.
        let zoom = element("zoom-page-1"), window = windowFrame
        for _ in 0..<4 where abs(zoom.frame.midY - window.midY) > window.height / 4 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let distance = max(-window.height / 3, min(window.height / 3, window.midY - zoom.frame.midY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        attachScreen()
        zoom.tap()
        _ = waitFor("zoom-close")
        attachScreen()
    }

    /// Walks welcome → setup → editor → cover → export, pausing at each
    /// screen for the host to capture every hinge pose, then folds and
    /// unfolds with the editor open and checks the session survived.
    @MainActor
    func testDuoTourAndFoldContinuity() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        // Setup reads the fixture folder in place of the system pickers.
        launch(["-ScreenshotSetupFixtureFolder", fixtures])
        createDocumentFromBrowser(capture: true)

        // The fixture lands straight on curation; walk back for source + welcome.
        _ = waitFor("curation-use-all", timeout: 40)
        checkpoint("04-setup-curation")
        tap("setup-back")
        _ = waitFor("source-photos")
        checkpoint("03-setup-source")
        tap("setup-back")
        _ = waitFor("welcome-create")
        checkpoint("02-welcome")

        // Forward through the whole setup flow to a generated book.
        tap("welcome-create")
        tap("curation-use-all")
        _ = waitFor("setup-shape-continue")
        tap("setup-shape-square")
        checkpoint("05-setup-shape")
        tap("setup-shape-continue")
        _ = waitFor("setup-format-continue")
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'preset-' AND identifier != 'preset-custom'")).firstMatch.tap()
        checkpoint("06-setup-format")
        tap("setup-format-continue")
        _ = waitFor("setup-create-book")
        checkpoint("07-setup-style")
        tap("setup-create-book")

        // Editor. The host leaves the hinge flat (inner display) after every
        // checkpoint, so the regular-width sidebar is on screen from here.
        _ = waitFor("toolbar-book-menu", timeout: 60)
        checkpoint("08-editor")
        XCTAssertTrue(waitFor("page-thumbnail-2").exists,
                      "Unfolded inner display should show the regular-width sidebar")
        XCTAssertTrue(element("page-thumbnail-0").isSelected,
                      "the editor should open on the cover whatever the pose")
        assertSingleDocumentBar()
        tap("page-thumbnail-2")
        checkpoint("09-editor-page")
        tap("page-thumbnail-0")
        _ = waitFor("cover-sheet")
        checkpoint("10-cover")

        // Fold continuity, part 1: the page selection survives fold → unfold
        // → fold → unfold (the scene moves between displays each time).
        tap("page-thumbnail-2")
        XCTAssertTrue(element("page-thumbnail-2").isSelected, "page 2 should be selected")

        checkpoint("11-fold-closed", poses: "closed")
        // Folded: the outer display is compact → the vertical page list.
        _ = waitFor("select-page-2")
        XCTAssertFalse(isRegularLayout, "Folded display should not show the sidebar")
        add(XCTAttachment(string: "folded select-page-2: label=\(element("select-page-2").label)"))

        checkpoint("12-unfold-flat", poses: "flat")
        _ = waitFor("page-thumbnail-2")
        XCTAssertTrue(element("page-thumbnail-2").isSelected,
                      "page 2 selection should survive fold → unfold")

        checkpoint("13-refold-closed", poses: "closed")
        _ = waitFor("select-page-2")
        XCTAssertFalse(isRegularLayout)
        checkpoint("14-restore-flat", poses: "flat")
        _ = waitFor("page-thumbnail-2")
        XCTAssertTrue(element("page-thumbnail-2").isSelected,
                      "page 2 selection should survive unfold → fold → unfold")

        // Part 2: the photo tray stays open across a fold (inspector on the
        // inner display, bottom sheet on the outer one).
        tap("tray-toggle")
        _ = waitFor("photo-tray")
        checkpoint("15-tray-fold", poses: "closed")
        XCTAssertTrue(waitFor("photo-tray").exists, "tray should stay open after folding")
        checkpoint("16-tray-unfold", poses: "flat")
        XCTAssertTrue(waitFor("photo-tray").exists, "tray should stay open after unfolding")
        assertSpreadBesideTray("tray open while unfolding")
        // …as the inspector beside the editor, not the phone sheet over it.
        XCTAssertTrue(waitFor("tray-toggle", timeout: 5).isHittable,
                      "editor toolbar should not be covered after unfolding with the tray open")
        tap("tray-toggle")

        // Part 3: a full-screen page zoom (compact only) must not cover the
        // inner display's editor after unfolding.
        checkpoint("17-zoom-fold", poses: "closed")
        tap("zoom-page-0")
        _ = waitFor("zoom-close")
        checkpoint("18-zoom-unfold", poses: "flat")
        XCTAssertTrue(waitFor("page-thumbnail-2").isHittable,
                      "page zoom should give way to the split editor after unfolding")

        // Export flow, started on the inner display, then folded: the zoom
        // from part 3 must not come back over it.
        tap("toolbar-export")
        _ = waitFor("export-flow-overlay")
        assertEditorToolbarInert("inner display")
        checkpoint("19-export-folded", poses: "closed")
        XCTAssertTrue(waitFor("export-flow-overlay").exists, "export flow should survive folding")
        assertEditorToolbarInert("outer display")
        XCTAssertFalse(element("zoom-close").waitForExistence(timeout: 3),
                       "a page zoom from before the unfold should not reappear on fold")
        checkpoint("20-export", poses: "half flat")
        XCTAssertTrue(waitFor("export-flow-overlay").exists, "export flow should survive unfolding")
    }

    /// The regular-width editor (iPad, iPhone Duo inner display) as it appears
    /// in the store screenshots: one clean bar, a working sidebar toggle and
    /// the document's rename menu. On iPad it is checked in both orientations.
    @MainActor
    func testRegularEditorChrome() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        _ = waitFor("page-thumbnail-0", timeout: 40)
        XCTAssertTrue(element("page-thumbnail-0").isSelected, "the editor should open on the cover")
        assertSingleDocumentBar()
        checkpoint(isPad ? "30-ipad-editor-landscape" : "30-duo-editor-inner", poses: isPad ? "shot" : "flat")

        if isPad {
            XCUIDevice.shared.orientation = .portrait
            _ = waitFor("page-thumbnail-0")
            assertSingleDocumentBar()
            checkpoint("31-ipad-editor-portrait", poses: "shot")
        } else {
            checkpoint("31-duo-editor-outer", poses: "closed")
            _ = waitFor("select-page-0")
            checkpoint("32-duo-editor-inner-again", poses: "flat")
            _ = waitFor("page-thumbnail-0")
        }

        // The sidebar toggle now lives in the document's bar.
        tap("sidebar-toggle")
        XCTAssertTrue(element("page-thumbnail-0").waitForNonExistence(timeout: 5), "sidebar should hide")
        tap("sidebar-toggle")
        XCTAssertTrue(waitFor("page-thumbnail-0", timeout: 5).exists, "sidebar should come back")

        // Rename still lives in the document title menu.
        app.navigationBars.buttons["Fixture Book"].firstMatch.tap()
        let rename = app.buttons.matching(NSPredicate(format: "label ==[c] 'Rename' OR label ==[c] 'Umbenennen'")).firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "document title menu should offer Rename")
        checkpoint(isPad ? "33-ipad-title-menu" : "33-duo-title-menu", poses: isPad ? "shot" : "flat")
    }

    /// The folded (outer) display is short: the choice each screen asks for
    /// and its action must be on screen without scrolling, not pushed below
    /// the fold by artwork or a two-line header.
    @MainActor
    func testFoldedDisplayKeepsDecisionsOnScreen() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        checkpoint("40-fold-before-launch", poses: "closed")
        launch(["-ScreenshotSetupFixtureFolder", fixtures])
        createDocumentFromBrowser()

        // Curation: the length choice sits above the bottom action bar.
        let selectBest = waitFor("curation-select-best", timeout: 40)
        checkpoint("41-folded-curation", poses: "closed")
        assertOnScreen("curation-measure", above: selectBest.frame.minY,
                       "curation length choice is below the fold")
        assertOnScreen("curation-length", above: selectBest.frame.minY,
                       "curation length options are below the fold")
        assertOnScreen("curation-select-best", "curation action is off screen")

        // Welcome: both ways to start a book are on the first screen.
        tap("setup-back")
        _ = waitFor("source-photos")
        checkpoint("42-folded-source", poses: "closed")
        tap("setup-back")
        _ = waitFor("welcome-create")
        checkpoint("43-folded-welcome", poses: "closed")
        assertOnScreen("welcome-create", "Create a new book is below the fold")
        assertOnScreen("welcome-create-from-folder", "New book from a folder is below the fold")

        // Setup steps: the header leaves room for the first choice card.
        tap("welcome-create")
        tap("curation-use-all")
        let shapeContinue = waitFor("setup-shape-continue")
        checkpoint("44-folded-shape", poses: "closed")
        assertOnScreen("setup-shape-landscape", above: shapeContinue.frame.minY,
                       "first book shape is cut off by the bottom bar")
        // One title line (largeTitle ~41 pt, title ~34 pt), not two.
        let title = waitFor("setup-title")
        XCTAssertLessThan(title.frame.height, 50,
                          "setup title wraps to two lines on the folded display: \(title.frame)")
    }

    /// The format panel in place of the keyboard on a phone; the size label used to wrap one character per line.
    @MainActor
    func testTextStyleBarFitsPhoneWidth() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        checkpoint("45-fold-before-text", poses: "closed")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        waitFor("slot-text-0", timeout: 40).doubleTap()
        _ = waitFor("text-editor-field")
        tap("text-editor-format")

        // The stepper with its label, which reads "35 pt, Size".
        let size = waitFor("text-editor-size")
        XCTAssertTrue(size.label.contains(" pt"), "no size in \(size.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "text-style-bar"
        shot.lifetime = .keepAlways
        add(shot)
        // One line is as high as the stepper's buttons, 32 pt.
        continueAfterFailure = true
        XCTAssertLessThan(size.frame.height, 40, "size label wraps: \(size.frame)")
        // iOS caps a menu label's width, so a long name (French) takes two lines.
        XCTAssertLessThan(waitFor("text-editor-font").frame.height, 60, "font name is squeezed")
        for id in ["text-editor-font", "text-editor-size", "text-editor-color", "text-editor-alignment"] {
            let frame = waitFor(id).frame
            XCTAssertTrue(frame.minX >= windowFrame.minX && frame.maxX <= windowFrame.maxX,
                          "\(id) at \(frame) leaves the window \(windowFrame)")
        }
    }

    /// Typing on the page, where the display is wide: a long line wraps in
    /// its box instead of running over the pages.
    @MainActor
    func testTypedLineWrapsInItsBox() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        waitFor("slot-text-0", timeout: 40).doubleTap()
        let field = waitFor("text-editor-field")
        _ = waitFor("format-panel")
        field.typeText(" and the whole crowd stood up to sing at noon")
        let spread = waitFor("cover-sheet").frame
        XCTAssertLessThanOrEqual(field.frame.width, spread.width / 2,
                                 "the text \(field.frame) is wider than its page on \(spread)")
    }

    /// With a keyboard, Undo takes back a look and then the words typed in one
    /// go, not a letter at a time, and Escape ends typing.
    @MainActor
    func testUndoAndEscapeWhileTyping() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        waitFor("slot-text-0", timeout: 40).doubleTap()
        let field = waitFor("text-editor-field")
        _ = waitFor("format-panel")
        // The simulator can drop Command keys after launch, so the words may
        // replace the old text or follow it.
        field.typeKey("a", modifierFlags: .command)
        let before = field.value as? String
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Dear all")
        let typed = field.value as? String
        XCTAssertTrue(typed?.hasSuffix("Dear all") == true && typed != before, "typed: \(typed ?? "nothing")")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey("b", modifierFlags: .command)
        field.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(field.value as? String, typed, "the first Undo is about the look")
        field.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(field.value as? String, before, "the second Undo is about all words")
        field.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertEqual(field.value as? String, typed)
        // UI tests can't send Escape on iOS. An iPad takes Cmd+period for it, an iPhone doesn't.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        field.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Escape should end typing")
    }

    /// Unfolded, the photo tray opens beside the spread, which stays whole
    /// and editable: no column overlays or clips it. Covers the tray opened
    /// on the inner display and the tray carried over from the outer one.
    @MainActor
    func testTrayBesideSpreadOnInnerDisplay() throws {
        try XCTSkipIf(fixtures.isEmpty, "Set TEST_RUNNER_DUO_FIXTURES to a folder of images")
        launch(["-newBookFromFixtureFolder", fixtures])
        createDocumentFromBrowser()
        _ = waitFor("page-thumbnail-2", timeout: 40)
        tap("page-thumbnail-2")

        tap("tray-toggle")
        _ = waitFor("photo-tray")
        checkpoint("50-tray-inner", poses: "flat")
        assertSpreadBesideTray("tray opened on the inner display")

        tap("tray-toggle")
        XCTAssertTrue(element("photo-tray").waitForNonExistence(timeout: 5), "tray should close")
        XCTAssertTrue(waitFor("page-thumbnail-2", timeout: 5).isHittable,
                      "the page sidebar should come back once the tray closes")

        checkpoint("51-tray-outer-open", poses: "closed")
        tap("tray-toggle")
        _ = waitFor("photo-tray")
        checkpoint("52-tray-unfolded", poses: "flat")
        assertSpreadBesideTray("tray carried over from the outer display")
    }

    /// The spread is fully visible next to the open tray and takes taps.
    private func assertSpreadBesideTray(_ context: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let spread = waitFor("spread-canvas", file: file, line: line)
        let tray = waitFor("photo-tray", file: file, line: line)
        XCTAssertFalse(spread.frame.intersects(tray.frame),
                       "spread \(spread.frame) overlaps the tray \(tray.frame) (\(context))", file: file, line: line)
        let sidebarRow = element("page-thumbnail-0")
        if sidebarRow.exists, sidebarRow.isHittable {
            XCTAssertGreaterThanOrEqual(spread.frame.minX, sidebarRow.frame.maxX,
                                        "spread runs under the page sidebar (\(context))", file: file, line: line)
        }
        XCTAssertTrue(spread.frame.minX >= windowFrame.minX && spread.frame.maxX <= windowFrame.maxX,
                      "spread \(spread.frame) is clipped by the window \(windowFrame) (\(context))",
                      file: file, line: line)
        let slot = spread.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'slot-photo-'")).firstMatch
        XCTAssertTrue(slot.waitForExistence(timeout: 5), "no photo slot on the spread", file: file, line: line)
        slot.tap()
        XCTAssertTrue(element("photo-actions-popover").waitForExistence(timeout: 5),
                      "tapping the spread with the tray open should select the photo (\(context))",
                      file: file, line: line)
        XCTAssertTrue(element("photo-tray").exists, "selecting a photo closed the tray (\(context))",
                      file: file, line: line)
        slot.tap()  // deselect
    }
}
