import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// A book can leave thousands of photos in the tray. Only the tiles near the
/// visible part may exist (each one decodes a photo), and scrolling to the
/// end and placing the last photo must still work.
final class PhotoTrayUITests: XCTestCase {
    private static let placed = 12
    private static let unplaced = 150

    private var folder: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoBooksTray-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<(Self.placed + Self.unplaced) { try writePhoto(index) }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func writePhoto(_ index: Int) throws {
        let (width, height) = [(320, 240), (240, 320), (300, 300), (360, 200)][index % 4]
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let share = CGFloat(index) / CGFloat(Self.placed + Self.unplaced)
        context.setFillColor(CGColor(srgbRed: share, green: 0.45, blue: 1 - share, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let url = folder.appendingPathComponent(String(format: "photo-%03d.png", index))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testALongTrayLoadsOnlyWhatIsSeenAndPlacesItsLastPhoto() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-newBookFromFixtureFolder", folder.path, "-unplacedPhotos", "\(Self.unplaced)",
                               "-ApplePersistenceIgnoreState", "YES",
                               // The checks below read English labels.
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) { app.typeKey("n", modifierFlags: .command) }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15), "No document window appeared")

        func any(_ format: String) -> XCUIElementQuery {
            app.descendants(matching: .any).matching(NSPredicate(format: format))
        }
        let pages = any("identifier BEGINSWITH 'page-thumbnail-'")
        XCTAssertTrue(pages.element(boundBy: 1).waitForExistence(timeout: 30))
        pages.element(boundBy: 1).click()
        let slot = any("identifier BEGINSWITH 'slot-photo-'").element(boundBy: 0)
        XCTAssertTrue(slot.waitForExistence(timeout: 10))
        slot.click()
        let replace = any("identifier == 'photo-action-replace'").firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.click()

        // Replace opens the tray.
        let tiles = any("identifier BEGINSWITH 'tray-item-'")
        XCTAssertTrue(any("identifier == 'tray-item-0'").firstMatch.waitForExistence(timeout: 10), "The tray shows no photos")
        XCTAssertGreaterThan(tiles.count, 3)
        XCTAssertLessThan(tiles.count, Self.unplaced / 2, "The tray built tiles nobody can see")
        keepScreenshot(app, "tray-top")

        let last = any("identifier == 'tray-item-\(Self.unplaced - 1)'").firstMatch
        // A point of the window: the tile under it goes away while scrolling.
        let tile = any("identifier == 'tray-item-0'").firstMatch.frame
        let window = app.windows.firstMatch
        let tray = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: tile.midX - window.frame.minX, dy: tile.midY - window.frame.minY))
        for _ in 0..<60 where !(last.exists && last.isHittable) { tray.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(last.isHittable, "The last photo cannot be reached")
        keepScreenshot(app, "tray-end")

        last.click()
        keepScreenshot(app, "tray-placed")
        // One fewer: the replaced photo is also the cover, so it stays placed.
        XCTAssertTrue(any("label == '\(Self.unplaced - 1) available' OR value == '\(Self.unplaced - 1) available'")
            .firstMatch.waitForExistence(timeout: 5), "The last photo was not placed")
    }
}
