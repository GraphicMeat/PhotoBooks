import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Temporary: pictures of the setup screens with macOS "Keyboard navigation" on.
final class FocusRingShots: XCTestCase {
    @MainActor
    func testShots() throws {
        continueAfterFailure = true
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FocusRingShots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<12 {
            let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: CGFloat(index) / 12, green: 0.5, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
            let url = folder.appendingPathComponent("f\(index).png")
            let out = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(out, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(out))
        }

        let app = XCUIApplication()
        app.launchArguments = ["-ScreenshotSetupFixtureFolder", folder.path, "-ScreenshotReview", "YES",
                               "-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-debugAppearance", "Dark", "-creditsFakeServer", "YES"]
        app.launch()
        if !app.windows.firstMatch.waitForExistence(timeout: 10) { app.typeKey("n", modifierFlags: .command) }

        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func click(_ id: String) {
            XCTAssertTrue(element(id).waitForExistence(timeout: 20), id)
            if element(id).exists { element(id).click() }
        }
        func shot(_ name: String) {
            Thread.sleep(forTimeInterval: 1)
            let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            picture.name = name
            picture.lifetime = .keepAlways
            add(picture)
        }
        func tab(_ times: Int) { for _ in 0..<times { app.typeKey(.tab, modifierFlags: []) } }

        click("curation-continue")
        click("setup-shape-portrait")
        shot("1-shape-clicked")
        tab(2); shot("2-shape-tab")
        click("setup-shape-continue")
        click("preset-custom")
        shot("3-custom-size-open")
        tab(1); shot("4-custom-size-tab")
        app.typeKey(.escape, modifierFlags: [])
        click("preset-trade-6x9")
        shot("5-size-clicked")
        click("setup-format-continue")
        click("setup-design-automatic")
        click("setup-page-color-000000")
        click("setup-page-color-FFFFFF")
        shot("6-white-clicked")
        for step in 1...3 { tab(1); shot("7-automatic-tab-\(step)") }
        click("setup-page-color-000000")
        shot("8-black-clicked-after-tab")
        app.terminate()
    }
}
