import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Regression for "Make key needs three presses and then jumps away": the
/// first press must visibly shrink the photo's page, every press until the
/// photo stands alone must shrink it again, and the view must stay on the page
/// the user was looking at — including for the lead photo, which the cover
/// duplicates.
final class KeyPhotoReflowUITests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    /// Same fixture-image generator as the other UITests (inlined: UITest
    /// bundles do not link test-support packages).
    private func writeFixtureImage(at url: URL, width: Int, height: Int,
                                   red: CGFloat, green: CGFloat, blue: CGFloat) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw NSError(domain: "fixtures", code: 1) }
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw NSError(domain: "fixtures", code: 2) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "fixtures", code: 3)
        }
    }

    private func makeFixtureFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooksKeyPhotoUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<18 {
            let landscape = index.isMultiple(of: 2)
            try writeFixtureImage(
                at: folder.appendingPathComponent(String(format: "fixture-%02d.png", index)),
                width: landscape ? 320 : 240,
                height: landscape ? 240 : 320,
                red: CGFloat(index % 3) * 0.4 + 0.1,
                green: CGFloat(index % 5) * 0.2,
                blue: CGFloat(index % 7) * 0.14)
        }
        return folder
    }

    @MainActor
    private func launch(fixtures: URL) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-newBookFromFixtureFolder", fixtures.path,
            "-ApplePersistenceIgnoreState", "YES"
        ]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10),
                      "No document window appeared")
        let thumbnails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        expectation(for: NSPredicate(format: "count >= 4"), evaluatedWith: thumbnails)
        waitForExpectations(timeout: 15)
        return app
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", identifier)).firstMatch
    }

    private func thumbnail(_ app: XCUIApplication, _ page: Int) -> XCUIElement {
        element(app, "page-thumbnail-\(page)")
    }

    /// The sidebar row the editor reports as the selected page.
    private func selectedPage(_ app: XCUIApplication) -> Int? {
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        return (0..<rows.count).first { thumbnail(app, $0).isSelected }
    }

    /// Photos the sidebar reports for `page`.
    private func photoCount(_ app: XCUIApplication, page: Int) -> Int? {
        (thumbnail(app, page).value as? String).flatMap { Int($0) }
    }

    /// Frames of every photo slot on the canvas — what the user sees change.
    private func canvasLayout(_ app: XCUIApplication) -> [String] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'slot-photo-'"))
            .allElementsBoundByIndex
            .map { element in
                let f = element.frame
                return "\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))"
            }
            .sorted()
    }

    /// Real click at a point, routed through the window's coordinate space
    /// (`XCUIElement.click()` mis-targets inside the zoomable canvas).
    @MainActor
    private func click(_ app: XCUIApplication, element target: XCUIElement) {
        let window = app.windows.firstMatch
        let wf = window.frame
        let f = target.frame
        window.coordinate(withNormalizedOffset: CGVector(
            dx: (f.midX - wf.minX) / wf.width,
            dy: (f.midY - wf.minY) / wf.height)).click()
    }

    /// Opens `page` and selects its photo slot `slot` — slot identifiers are
    /// page-local, so both pages of the spread may carry the same one.
    @MainActor
    private func selectPhoto(_ app: XCUIApplication, page: Int, slot: Int,
                             file: StaticString = #filePath, line: UInt = #line) {
        thumbnail(app, page).click()
        // Positive control: the hooks this test reads must work at all.
        let opened = expectation(for: NSPredicate(format: "isSelected == true"),
                                 evaluatedWith: thumbnail(app, page))
        wait(for: [opened], timeout: 5)
        XCTAssertNotNil(photoCount(app, page: page),
                        "sidebar row exposes no photo count: \(app.debugDescription)",
                        file: file, line: line)

        let slots = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@", "slot-photo-\(slot)"))
        let key = element(app, "photo-action-key")
        for candidate in slots.allElementsBoundByIndex {
            click(app, element: candidate)
            if key.waitForExistence(timeout: 3), selectedPage(app) == page { return }
            app.typeKey(.escape, modifierFlags: [])
            thumbnail(app, page).click()
        }
        XCTFail("no slot-photo-\(slot) selected page \(page)", file: file, line: line)
    }

    /// The first interior page holding at least `minimum` photos.
    private func page(_ app: XCUIApplication, holdingAtLeast minimum: Int,
                      file: StaticString = #filePath, line: UInt = #line) -> Int {
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        for page in 1..<rows.count where (photoCount(app, page: page) ?? 0) >= minimum {
            return page
        }
        XCTFail("no page holds \(minimum) photos", file: file, line: line)
        return 1
    }

    @MainActor
    func testEveryKeyPressShrinksThePageAndStaysOnIt() throws {
        let app = launch(fixtures: try makeFixtureFolder())
        continueAfterFailure = true

        let target = page(app, holdingAtLeast: 3)
        // Not the page's first photo: a photo that opens its page never had to
        // move, so it can't catch the jump.
        selectPhoto(app, page: target, slot: 1)
        let key = element(app, "photo-action-key")

        var count = try XCTUnwrap(photoCount(app, page: target))
        var press = 0
        while count > 1, key.exists, key.isEnabled, press < 6 {
            press += 1
            let layoutBefore = canvasLayout(app)
            key.click()
            Thread.sleep(forTimeInterval: 1)

            let now = photoCount(app, page: target) ?? -1
            let selected = selectedPage(app)
            print("key press \(press): page \(target) \(count) -> \(now) photos, selected page \(String(describing: selected))")
            XCTAssertLessThan(now, count, "press \(press) did not shrink page \(target)")
            XCTAssertNotEqual(canvasLayout(app), layoutBefore, "press \(press) changed nothing on the canvas")
            XCTAssertEqual(selected, target, "press \(press) moved the view off page \(target)")
            XCTAssertTrue(key.exists, "press \(press) lost the photo selection")
            count = now
        }
        XCTAssertEqual(count, 1, "pressing Make key to its limit should leave the photo alone on its page")
        XCTAssertFalse(key.exists && key.isEnabled, "Make key should be disabled once the photo is alone")
    }

    /// The cover duplicates the book's lead photo, so following the photo by id
    /// used to land on the cover.
    @MainActor
    func testKeyOnLeadPhotoStaysOnItsInteriorPage() throws {
        let app = launch(fixtures: try makeFixtureFolder())
        selectPhoto(app, page: 1, slot: 0)
        let before = try XCTUnwrap(photoCount(app, page: 1))
        XCTAssertGreaterThan(before, 1, "fixture's first page should have companions")

        element(app, "photo-action-key").click()
        Thread.sleep(forTimeInterval: 1)

        XCTAssertEqual(selectedPage(app), 1, "first press moved the view off page 1")
        XCTAssertLessThan(photoCount(app, page: 1) ?? -1, before, "first press did not shrink page 1")
    }
}
