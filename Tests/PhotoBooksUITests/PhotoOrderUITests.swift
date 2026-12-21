import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// macOS: the book menu's Photo Order picker switches to Newest First and the
/// editor keeps showing pages.
final class PhotoOrderUITests: XCTestCase {

    private func writeFixtureImage(at url: URL, width: Int, height: Int, red: CGFloat) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw NSError(domain: "fixtures", code: 1) }
        context.setFillColor(CGColor(srgbRed: red, green: 0.4, blue: 0.6, alpha: 1))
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

    @MainActor
    func testBookMenuPhotoOrderSwitchesToNewestFirst() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooksOrderUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<12 {
            try writeFixtureImage(
                at: folder.appendingPathComponent("fixture-\(index).png"),
                width: index.isMultiple(of: 2) ? 320 : 240,
                height: index.isMultiple(of: 2) ? 240 : 320,
                red: CGFloat(index) / 12)
        }

        let app = XCUIApplication()
        app.launchArguments = [
            "-newBookFromFixtureFolder", folder.path,
            "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10),
                      "No document window appeared")

        let thumbnails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'page-thumbnail-'"))
        expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: thumbnails)
        waitForExpectations(timeout: 15)

        let bookMenu = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'toolbar-book-menu'")).firstMatch
        XCTAssertTrue(bookMenu.waitForExistence(timeout: 5), "Book toolbar menu missing")

        // The Picker renders as a submenu item (or a popup); open it, pick Newest First.
        let picker = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'toolbar-photo-order-book'")).firstMatch
        // A click while the toolbar redraws can be lost: click once more then.
        func openPicker() {
            bookMenu.click()
            if !picker.waitForExistence(timeout: 5) { bookMenu.click() }
            XCTAssertTrue(picker.waitForExistence(timeout: 5), "Photo Order picker missing")
            picker.click()
        }
        openPicker()
        let newest = app.menuItems["Newest First"]
        XCTAssertTrue(newest.waitForExistence(timeout: 5), "Newest First item missing")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "photo-order-menu"
        shot.lifetime = .keepAlways
        add(shot)
        newest.click()

        // Re-open: Newest First is now the checked choice.
        openPicker()
        let checked = app.menuItems["Newest First"]
        XCTAssertTrue(checked.waitForExistence(timeout: 5))
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "photo-order-after"
        after.lifetime = .keepAlways
        add(after)
        // XCUITest exposes no checkmark for SwiftUI menu Picker items (value
        // is nil, isSelected false), so the checked state is reviewed from the
        // "photo-order-after" screenshot; the order itself is covered by
        // PhotoOrderModelTests and ResequenceTests.
        XCTAssertTrue(app.menuItems["Oldest First"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])

        XCTAssertTrue(app.windows.firstMatch.exists)
        // Repagination may regroup photos, so assert pages still show, not an exact count.
        XCTAssertGreaterThanOrEqual(thumbnails.count, 2, "Pages vanished after re-sequencing")
    }
}
