import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Right click on a page: empty page before it, a photo and text on that page,
/// then a page out of a design.
final class PageMenuUITests: XCTestCase {

    private func writeFixtureImage(at url: URL, hue: CGFloat) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: hue, green: 0.4, blue: 1 - hue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    @MainActor
    func testInsertEmptyPageFillItAndInsertATemplatePage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoBooksPageMenu-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<10 { try writeFixtureImage(at: folder.appendingPathComponent("fixture-\(index).png"), hue: CGFloat(index) / 10) }

        let app = XCUIApplication()
        app.launchArguments = ["-newBookFromFixtureFolder", folder.path, "-unplacedPhotos", "4", "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) { app.typeKey("n", modifierFlags: .command) }

        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
        }
        func keep(_ name: String) {
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let thumbnails = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        XCTAssertTrue(element("page-thumbnail-1").waitForExistence(timeout: 20))
        let count = thumbnails.count

        // An empty page from the page list, with its choices on it.
        element("page-thumbnail-1").rightClick()
        keep("menu")
        app.menuItems["page-insert"].firstMatch.hover()
        app.menuItems["page-insert-empty"].firstMatch.hover()
        keep("insert menu")
        app.menuItems["page-insert-before"].firstMatch.click()
        expectation(for: NSPredicate(format: "count == \(count + 1)"), evaluatedWith: thumbnails)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(element("page-add-photo-text").waitForExistence(timeout: 5))
        XCTAssertTrue(element("page-add-text").exists && element("page-add-photo").exists)
        keep("empty page")

        // Photo and text: the tray opens, and its first photo lands on the page.
        element("page-add-photo-text").click()
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'tray-item-0'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.click()
        XCTAssertTrue(element("slot-text-0").waitForExistence(timeout: 5))
        XCTAssertFalse(element("page-add-text").exists, "The buttons are for empty pages only")
        keep("photo and text")

        // One more place beside them, and another layout.
        element("slot-photo-0").rightClick()
        app.menuItems["page-add-photo"].firstMatch.click()
        XCTAssertTrue(element("slot-photo-1").waitForExistence(timeout: 5))
        keep("place for a photo")
        let place = element("slot-photo-1").frame
        element("slot-photo-0").rightClick()
        app.menuItems["page-shuffle"].firstMatch.click()
        for _ in 0..<20 where element("slot-photo-1").frame == place { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertNotEqual(element("slot-photo-1").frame, place, "Shuffle changed nothing")
        keep("shuffled")

        // A page of a design, from the editor.
        element("slot-photo-0").rightClick()
        app.menuItems["page-insert"].firstMatch.hover()
        app.menuItems["page-insert-template"].firstMatch.hover()
        app.menuItems["page-template-after"].firstMatch.click()
        let design = element("setup-design-salon")
        XCTAssertTrue(design.waitForExistence(timeout: 10))
        keep("designs")
        design.click()
        XCTAssertTrue(element("template-page-0").waitForExistence(timeout: 10))
        keep("pages of a design")
        element("template-page-0").click()
        XCTAssertTrue(element("template-page-0").waitForNonExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(thumbnails.count, count + 2)
        keep("template page in the book")
    }
}
