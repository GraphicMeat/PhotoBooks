import AppKit
import CoreGraphics
import ImageIO
import StoreKitTest
import UniformTypeIdentifiers
import XCTest

/// Paying once per book, end to end on macOS: real StoreKit 2 purchases
/// against the local StoreKit file (StoreKitTest takes the payment without a
/// dialog) and the DEBUG in-memory credits server (`-creditsFakeServer YES`).
///
/// Isolation: every test clears the StoreKit test transactions before and
/// after. The fake server keeps wallets in memory and receipts and caches in
/// a new temporary folder at every launch, so the Keychain and the real
/// Application Support folder are never touched, and a relaunch starts with
/// no archive: only the book file can carry a receipt across it. Books and
/// exports live in the runner's own temporary folders, deleted afterwards.
/// Texts are matched in English whatever the Mac's language, prices in US
/// dollars (the StoreKit file's prices in the session's US storefront).
///
/// `BOOK_CREDITS_APPEARANCE=Dark` in the runner's environment
/// (`TEST_RUNNER_BOOK_CREDITS_APPEARANCE=Dark xcodebuild test …`) runs the
/// app in dark mode, and `BOOK_CREDITS_PICTURES=1` moves the window to the
/// bottom left corner first, away from dialogs in the middle of the screen.
final class BookCreditsTests: XCTestCase {
    /// Held for the whole test: deallocating the session tears down the
    /// fake store the app under test is talking to.
    private var session: SKTestSession!
    private var folders: [URL] = []
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let url = try XCTUnwrap(
            Bundle(for: BookCreditsTests.self).url(forResource: "PhotoBooks", withExtension: "storekit"),
            "PhotoBooks.storekit is not bundled in the UI test target")
        session = try SKTestSession(contentsOf: url)
        // Reset FIRST: resetToDefaultState() also resets disableDialogs, and
        // with dialogs on the purchase stalls behind a confirm sheet.
        session.resetToDefaultState()
        session.clearTransactions()
        session.storefront = "USA"
        session.locale = Locale(identifier: "en_US")
        session.disableDialogs = true
    }

    override func tearDown() {
        if let app, (testRun?.totalFailureCount ?? 0) > 0, app.state == .runningForeground {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "failure-tree"
            tree.lifetime = .keepAlways
            add(tree)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "failure-screen"
            shot.lifetime = .keepAlways
            add(shot)
        }
        app?.terminate()
        session?.clearTransactions()
        session = nil
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
    }

    // MARK: - Tests

    /// A free export carries two sponsor pages. Buying 3 books and using 1
    /// removes them; the next export of the same book skips the step, and
    /// "Books and purchases" says 2 are left.
    @MainActor
    func testThreeBooksBoughtOneUsedTheExportIsCleanAndTwoAreLeft() throws {
        let exports = try makeFolder("Exports")
        launch(fixture: try fixtureFolder())

        // Free export: the step shows the App Store prices and the savings.
        openBookStep()
        let three = app.buttons["export-buy-books3"]
        XCTAssertTrue(three.waitForExistence(timeout: 20), "The App Store prices never loaded")
        XCTAssertEqual(app.buttons["export-buy-books1"].label, "1 book, $4.99")
        XCTAssertEqual(three.label, "3 books, $12.00, save 19%")
        XCTAssertEqual(app.buttons["export-buy-books10"].label, "10 books, $24.99, save 49%")
        XCTAssertEqual(app.buttons["export-buy-lifetime"].label, "Lifetime, $99.99")
        XCTAssertFalse(app.buttons["export-use-credit"].exists)
        picture("01-book-step-prices")

        // The account opens from the step, and closing it comes back here.
        app.buttons["export-account"].click()
        XCTAssertTrue(app.buttons["profile-done"].waitForExistence(timeout: 10), "The account did not open")
        app.buttons["profile-done"].click()
        XCTAssertTrue(app.buttons["profile-done"].waitForNonExistence(timeout: 5))

        // Back walks the steps, and Continue returns to each.
        app.buttons["export-book-continue"].click()
        XCTAssertTrue(app.buttons["export-single-file"].waitForExistence(timeout: 10))
        picture("01b-export-type")
        app.buttons["export-step-back"].click()
        XCTAssertTrue(three.waitForExistence(timeout: 20), "Back did not return to the book step")
        app.buttons["export-step-back"].click()
        XCTAssertTrue(app.buttons["preflight-continue"].waitForExistence(timeout: 10), "Back did not return to the check")
        XCTAssertFalse(app.buttons["export-step-back"].exists, "The first step has a Back button")
        app.buttons["preflight-continue"].click()
        XCTAssertTrue(three.waitForExistence(timeout: 20))
        app.buttons["export-book-continue"].click()
        let free = try export(to: exports.appendingPathComponent("free.pdf"), checkingThankYou: true)

        // Buy 3: the step offers a credit.
        openBookStep()
        XCTAssertTrue(three.waitForExistence(timeout: 20))
        three.click()
        let useCredit = app.buttons["export-use-credit"]
        XCTAssertTrue(useCredit.waitForExistence(timeout: 30), "Buying 3 books did not offer a credit")
        XCTAssertTrue(text("You have 3 books left.").exists)
        XCTAssertFalse(app.buttons["export-buy-books1"].exists, "The pack list stays next to the credit")
        picture("02-has-credits")

        // Use 1: this book is paid.
        useCredit.click()
        XCTAssertTrue(text("No sponsor pages in this book, in any format.").waitForExistence(timeout: 30),
                      "Using a credit did not unlock the book")
        XCTAssertTrue(text("You have 2 books left.").exists)
        let cont = app.buttons["export-book-continue"]
        XCTAssertEqual(cont.label, "Continue")
        picture("03-just-unlocked")
        cont.click()
        let paid = try export(to: exports.appendingPathComponent("paid.pdf"))

        XCTAssertEqual(free.numberOfPages, paid.numberOfPages + 2, "A digital free export adds exactly two pages")
        XCTAssertEqual(sponsorPages(free), 2, "The free export does not have 2 sponsor pages. They are "
                       + "counted by link annotations to mailvaultapp.com: a sponsor page without that link "
                       + "counts as none")
        XCTAssertEqual(sponsorPages(paid), 0, "The paid export still has sponsor pages")
        for pdf in [free, paid] {
            XCTAssertTrue(pdf.isEncrypted, "Exports must be locked against changes")
            XCTAssertTrue(pdf.isUnlocked, "Exports must open without a password")
        }

        // Again: no step, still clean, no second credit.
        openExport()
        XCTAssertTrue(app.buttons["export-single-file"].waitForExistence(timeout: 10), "A paid book showed the step")
        XCTAssertFalse(app.descendants(matching: .any)["export-book-step"].exists, "A paid book showed the step")
        let again = try export(to: exports.appendingPathComponent("again.pdf"))
        XCTAssertEqual(sponsorPages(again), 0)
        XCTAssertEqual(again.numberOfPages, paid.numberOfPages)

        openProfile()
        XCTAssertEqual(app.descendants(matching: .any)["profile-balance"].value as? String, "2 books left to export")
        XCTAssertTrue(historyRow("Used 1 for a book").exists)
        XCTAssertTrue(historyRow("Bought 3 books").exists)
        XCTAssertTrue(app.buttons["profile-buy-more"].exists)
        picture("04-profile-history")
        app.buttons["profile-done"].click()

        XCTAssertEqual(session.allTransactions().map(\.productIdentifier), ["com.graphicMeat.PhotoBooks.books.3"])
    }

    /// The receipt alone marks the saved book as changed: closing it saves
    /// `unlock.json` without any edit, and the book opened in a relaunched
    /// app (whose receipt archive is new and empty) still exports clean.
    @MainActor
    func testTheReceiptIsSavedInTheBookAndUnlocksItAfterAReopen() throws {
        let photos = try fixtureFolder()
        let books = try makeFolder("Books")
        let book = books.appendingPathComponent("Paid.photobookGraphicMeat")
        let receipt = book.appendingPathComponent("unlock.json")
        launch(fixture: photos)

        // Saved before paying: no receipt yet.
        app.typeKey("s", modifierFlags: .command)
        save(in: books, name: "Paid")
        XCTAssertTrue(waitForFile(book.appendingPathComponent("book.json")), "The book was never saved")
        XCTAssertFalse(FileManager.default.fileExists(atPath: receipt.path))

        // Pay for it, export nothing, change nothing.
        openBookStep()
        let one = app.buttons["export-buy-books1"]
        XCTAssertTrue(one.waitForExistence(timeout: 20), "The App Store prices never loaded")
        one.click()
        let useCredit = app.buttons["export-use-credit"]
        XCTAssertTrue(useCredit.waitForExistence(timeout: 30))
        useCredit.click()
        XCTAssertTrue(text("No sponsor pages in this book, in any format.").waitForExistence(timeout: 30))
        app.buttons["export-book-cancel"].click()
        XCTAssertTrue(app.descendants(matching: .any)["export-book-step"].waitForNonExistence(timeout: 5))

        // Closing a changed, saved book saves it without asking.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["page-thumbnail-0"].waitForNonExistence(timeout: 10),
                      "The book window did not close")
        XCTAssertTrue(waitForFile(receipt), "Closing the book did not save its receipt")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: receipt))
        XCTAssertTrue("\(saved)".contains("v1."), "unlock.json holds no signed receipt: \(saved)")

        // A new app: new fake server, new empty archive.
        app.terminate()
        launch(fixture: nil)
        app.typeKey("o", modifierFlags: .command)
        openInPanel(book)
        waitForBook()

        openExport()
        XCTAssertTrue(app.buttons["export-single-file"].waitForExistence(timeout: 10),
                      "The reopened book is not unlocked")
        XCTAssertFalse(app.descendants(matching: .any)["export-book-step"].exists)
        let reopened = try export(to: books.appendingPathComponent("reopened.pdf"))
        XCTAssertEqual(sponsorPages(reopened), 0)
        XCTAssertEqual(session.allTransactions().count, 1)
    }

    /// StoreKit takes the payment while the server cannot be reached, and
    /// the app quits before it could send it. The next launch, online, sends
    /// the unfinished transaction: 1 book.
    ///
    /// That it is then finished cannot be shown here: StoreKit Testing drops
    /// an unfinished consumable from `Transaction.unfinished` by itself about
    /// 1 to 1.5 s after the purchase, finished or not.
    ///
    /// Sensitive to host load: the first launch must quit within that window,
    /// so nothing runs between the payment note and the quit (outside picture
    /// mode), and every other check waits until after it. On a busy Mac the
    /// relaunch can find nothing to send; the failure message says so.
    @MainActor
    func testAPaymentMadeOfflineArrivesAfterARelaunch() throws {
        let photos = try fixtureFolder()
        launch(fixture: photos, ["-creditsFakeOffline", "atPurchase"])
        openBookStep()
        let one = app.buttons["export-buy-books1"]
        XCTAssertTrue(one.waitForExistence(timeout: 20), "The App Store prices never loaded")
        one.click()
        let onItsWay = text("Your payment went through. Your books will appear here in a moment.")
            .waitForExistence(timeout: 30)
        if picturesMode {
            // Costs time StoreKit Testing may not give: picture runs only.
            XCTAssertFalse(app.buttons["export-use-credit"].exists)
            picture("05-payment-on-its-way")
        }
        app.terminate()
        XCTAssertTrue(onItsWay, "The payment was not shown as on its way")
        XCTAssertEqual(session.allTransactions().map(\.productIdentifier), ["com.graphicMeat.PhotoBooks.books.1"])

        // Online again: the unfinished transaction is sent at launch.
        launch(fixture: photos)
        openProfile()
        waitForBalance(1, "The payment never arrived after the relaunch. If the app is unchanged, "
                       + "StoreKit Testing may have dropped the unfinished transaction before the "
                       + "first launch quit (host under load)")
        XCTAssertTrue(historyRow("Bought 1 book").exists)
        app.buttons["profile-done"].click()
        XCTAssertEqual(session.allTransactions().count, 1)
    }

    /// Lifetime bought on the book step: no packs and no credit, a clean
    /// export, later exports skip the step, and the profile is unlimited.
    @MainActor
    func testLifetimeNeedsNoCreditsAndLaterExportsSkipTheStep() throws {
        let exports = try makeFolder("Exports")
        launch(fixture: try fixtureFolder())
        openBookStep()
        let lifetime = app.buttons["export-buy-lifetime"]
        XCTAssertTrue(lifetime.waitForExistence(timeout: 20), "The App Store prices never loaded")
        lifetime.click()
        XCTAssertTrue(text("Lifetime is active. No sponsor pages in this book.").waitForExistence(timeout: 30),
                      "Buying lifetime did not show it")
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'export-buy-'"))
        XCTAssertEqual(buttons.count, 0, "Lifetime still offers packs")
        XCTAssertFalse(app.buttons["export-use-credit"].exists)
        picture("06-lifetime")
        app.buttons["export-book-continue"].click()
        let first = try export(to: exports.appendingPathComponent("lifetime.pdf"))
        XCTAssertEqual(sponsorPages(first), 0)
        XCTAssertTrue(first.isEncrypted)

        openExport()
        XCTAssertTrue(app.buttons["export-single-file"].waitForExistence(timeout: 10),
                      "Lifetime showed the step again")
        XCTAssertFalse(app.descendants(matching: .any)["export-book-step"].exists, "Lifetime showed the step again")
        app.typeKey(.escape, modifierFlags: [])

        openProfile()
        let balance = app.descendants(matching: .any)["profile-balance"]
        let shown = "\(balance.label) \(balance.value as? String ?? "")"
        XCTAssertTrue(shown.contains("Unlimited"), "Profile balance: \(shown)")
        XCTAssertFalse(app.buttons["profile-buy-more"].exists, "Lifetime still offers Buy more")
        XCTAssertTrue(historyRow("Bought lifetime").exists)
        picture("07-profile-lifetime")
        app.buttons["profile-done"].click()
        XCTAssertEqual(session.allTransactions().map(\.productIdentifier), ["com.graphicMeat.PhotoBooks.lifetime"])
    }

    // MARK: - App

    @MainActor
    private func launch(fixture: URL?, _ extra: [String] = []) {
        app = XCUIApplication()
        var arguments = [
            "-ApplePersistenceIgnoreState", "YES",
            // Menus and texts are matched in English, whatever the Mac's language.
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-creditsFakeServer", "YES"
        ]
        if let fixture { arguments += ["-newBookFromFixtureFolder", fixture.path] }
        if let look = ProcessInfo.processInfo.environment["BOOK_CREDITS_APPEARANCE"] {
            arguments += ["-debugAppearance", look]  // Dark or Light
        }
        app.launchArguments = arguments + extra
        app.launch()
        guard fixture != nil else {
            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "No window after launch")
            return
        }
        if !app.windows.firstMatch.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
        }
        waitForBook()
        if picturesMode { moveWindowAside() }
    }

    /// `BOOK_CREDITS_PICTURES=1`: the pictures run (screens-task10/pics.sh),
    /// first run on the mini 2026-12-20.
    private var picturesMode: Bool { ProcessInfo.processInfo.environment["BOOK_CREDITS_PICTURES"] == "1" }

    /// Drags the book window to the bottom left corner of the visible screen
    /// by the empty toolbar space right of the title. (The sidebar's top
    /// does not move the window: grabbing there left it where it was.)
    @MainActor
    private func moveWindowAside() {
        let window = app.windows.firstMatch
        let frame = window.frame
        guard let screen = NSScreen.main else { return }
        // XCUI measures from the top left, AppKit from the bottom left.
        let bottom = screen.frame.height - screen.visibleFrame.minY
        let grab = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.width / 2 - 40, dy: 25))
        grab.click(forDuration: 0.3, thenDragTo: grab.withOffset(
            CGVector(dx: screen.visibleFrame.minX - frame.minX, dy: bottom - frame.maxY)))
        XCTAssertNotEqual(window.frame.minX, frame.minX, "The window did not move")
    }

    /// The book has to be laid out before export has anything to render.
    @MainActor
    private func waitForBook() {
        let thumbnails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        let laidOut = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= 3"), object: thumbnails)
        XCTAssertEqual(XCTWaiter.wait(for: [laidOut], timeout: 30), .completed, "The book was never laid out")
    }

    /// File > Export… (Unicode ellipsis, so matched by prefix), past the check step.
    @MainActor
    private func openExport() {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuBars.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Export'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "No File > Export… item")
        item.click()
        let check = app.buttons["preflight-continue"]
        XCTAssertTrue(check.waitForExistence(timeout: 10), "The check step never appeared")
        check.click()
    }

    @MainActor
    private func openBookStep() {
        openExport()
        XCTAssertTrue(app.descendants(matching: .any)["export-book-step"].waitForExistence(timeout: 10),
                      "The book step never appeared")
    }

    /// "Books and Purchases…" in the app menu, over the book window.
    @MainActor
    private func openProfile() {
        app.menuBars.menuBarItems.element(boundBy: 1).click()
        let item = app.menuBars.menuItems["Books and Purchases…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "No Books and Purchases… item")
        item.click()
        XCTAssertTrue(app.buttons["profile-done"].waitForExistence(timeout: 10), "Books and purchases did not open")
    }

    /// "1 book left to export": the balance read from the server, not the
    /// "–" shown before it. A Mac static text carries its words as its value.
    @MainActor
    private func waitForBalance(_ count: Int, _ message: String) {
        let balance = app.descendants(matching: .any)["profile-balance"]
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", "\(count) "),
                                              object: balance)
        if XCTWaiter.wait(for: [shown], timeout: 30) != .completed {
            XCTFail("\(message). Balance: \(String(describing: balance.exists ? balance.value : nil))")
        }
    }

    /// A text of the book step, as a plain text or inside a note.
    @MainActor
    private func text(_ string: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR value == %@", string, string)).firstMatch
    }

    /// A history row reads "<date>, <text>" (its value: only texts in there).
    @MainActor
    private func historyRow(_ string: String) -> XCUIElement {
        app.descendants(matching: .any)["profile-history"].staticTexts
            .matching(NSPredicate(format: "value ENDSWITH %@", string)).firstMatch
    }

    // MARK: - Export

    /// The destination step (digital PDF, the default type), the save panel
    /// and the thank-you steps. Returns the PDF once it is on disk.
    /// `checkingThankYou` also checks the three thank-you steps: they stay in
    /// the main window, Share is offered, Done only on the last step.
    @MainActor
    private func export(to url: URL, checkingThankYou: Bool = false) throws -> CGPDFDocument {
        let single = app.buttons["export-single-file"]
        XCTAssertTrue(single.waitForExistence(timeout: 10), "The destination step never appeared")
        single.click()
        save(in: url.deletingLastPathComponent(), name: url.deletingPathExtension().lastPathComponent)
        XCTAssertTrue(app.buttons["export-open-file"].waitForExistence(timeout: 30), "The export never finished")
        let done = app.buttons["export-done"]
        if checkingThankYou {
            XCTAssertTrue(app.buttons["export-share"].exists, "The thank-you step offers no Share")
            XCTAssertFalse(app.windows["Export — PhotoBooks"].exists,
                           "Thank-you content should stay inside the main window")
            for _ in 0..<2 {
                XCTAssertFalse(done.exists, "Done showed before the last thank-you step")
                let next = app.buttons["export-next"]
                XCTAssertTrue(next.waitForExistence(timeout: 5))
                next.click()
            }
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["export-next"].exists, "Next is still there at Done")
        } else {
            for _ in 0..<5 where app.buttons["export-next"].exists {
                app.buttons["export-next"].click()
            }
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.click()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForFile(url), "\(url.lastPathComponent) was never written")
        return try XCTUnwrap(CGPDFDocument(url as CFURL))
    }

    /// The sandboxed save panel is a remote view bridged into the app's own
    /// accessibility tree. ⇧⌘G goes to the folder; once the Where pop-up
    /// shows it, the name goes in and Return saves.
    @MainActor
    private func save(in folder: URL, name: String) {
        let field = app.textFields["saveAsNameTextField"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The save panel never appeared")
        field.click()
        goTo(folder.path)
        let there = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", folder.lastPathComponent),
                                              object: app.popUpButtons["where popup"])
        XCTAssertEqual(XCTWaiter.wait(for: [there], timeout: 10), .completed,
                       "The save panel did not go to \(folder.lastPathComponent)")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(name)
        app.typeKey(.return, modifierFlags: [])
    }

    /// The open panel: ⇧⌘G selects the book, Return opens it.
    @MainActor
    private func openInPanel(_ file: URL) {
        goTo(file.path)
        app.typeKey(.return, modifierFlags: [])
    }

    /// ⇧⌘G, the path, Return, once the Go To field is up (a panel that is
    /// still opening ignores the first ⇧⌘G). Returns once the field closed.
    @MainActor
    private func goTo(_ path: String) {
        let field = app.textFields["PathTextField"]
        for _ in 0..<3 where !field.exists {
            app.typeKey("g", modifierFlags: [.command, .shift])
            _ = field.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(field.exists, "The Go To field never appeared")
        app.typeText(path)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "The Go To field did not close")
    }

    // MARK: - Files

    private func makeFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooksCredits\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folders.append(folder)
        return folder
    }

    /// Six plain photos in the runner's own temporary folder: the runner is
    /// sandboxed read-only outside its container, and the Debug app's
    /// entitlements let it read there.
    private func fixtureFolder() throws -> URL {
        let photos = try makeFolder("Photos")
        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (0.9, 0.2, 0.2), (0.2, 0.7, 0.3), (0.2, 0.3, 0.9),
            (0.9, 0.7, 0.1), (0.6, 0.2, 0.7), (0.1, 0.7, 0.7)
        ]
        for (index, color) in colors.enumerated() {
            let landscape = index.isMultiple(of: 2)
            let width = landscape ? 320 : 240, height = landscape ? 240 : 320
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw NSError(domain: "fixtures", code: 1) }
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let url = photos.appendingPathComponent("fixture-\(index).png")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
        return photos
    }

    /// Waits up to 15 seconds for a file the app writes.
    private func waitForFile(_ url: URL) -> Bool {
        let exists = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: url.path) }, object: nil)
        return XCTWaiter.wait(for: [exists], timeout: 15) == .completed
    }

    /// Pages that link to the sponsor's site, as the sponsor page does.
    private func sponsorPages(_ document: CGPDFDocument) -> Int {
        (1...max(1, document.numberOfPages)).filter { number in
            guard let page = document.page(at: number)?.dictionary else { return false }
            var annotations: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations else { return false }
            return (0..<CGPDFArrayGetCount(annotations)).contains { index in
                var annotation: CGPDFDictionaryRef?, action: CGPDFDictionaryRef?, uri: CGPDFStringRef?
                guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                      CGPDFDictionaryGetDictionary(annotation, "A", &action), let action,
                      CGPDFDictionaryGetString(action, "URI", &uri), let uri,
                      let link = CGPDFStringCopyTextString(uri) as String? else { return false }
                return link.contains("mailvaultapp.com")
            }
        }.count
    }

    /// The app window as it looks, kept with the results.
    @MainActor
    private func picture(_ name: String) {
        let appearance = ProcessInfo.processInfo.environment["BOOK_CREDITS_APPEARANCE"] == "Dark" ? "dark" : "light"
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "\(name)-\(appearance)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
