import CoreText
import Foundation
import Testing
import PhotoBookCore
@testable import PhotoBookRender

@MainActor @Suite struct DownloadedFontsTests {

    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)

    /// The list in PhotoBookCore says what every Mac, iPhone and iPad has.
    @Test func systemFontsOfTheTemplatesAreHere() {
        for name in Set(StarterTemplate.all.flatMap(\.fonts)) where StarterTemplate.googleFonts[name] == nil {
            #expect(DownloadedFonts.isAvailable(name), "\(name)")
        }
    }

    @Test func onlyDownloadableFontsAreMissing() {
        let fonts = DownloadedFonts(folder: folder) { _ in Data() }
        #expect(fonts.missing(["Helvetica", "NoSuchFont-Regular"]).isEmpty)
    }

    @Test(arguments: ["", "src: url(https://example.com/font.ttf)", "src: url(https://fonts.gstatic.com/a.ttf)"])
    func badAnswersAreNoFonts(css: String) async {
        let fonts = DownloadedFonts(folder: folder) { url in
            url.host() == "fonts.googleapis.com" ? Data(css.utf8) : Data("<html>".utf8)
        }
        await #expect(throws: URLError.self) { try await fonts.download(["Anton-Regular"]) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty != false)
    }

    @Test func asksGoogleForTheRightWeight() async {
        let fonts = DownloadedFonts(folder: folder) { url in
            #expect(url.absoluteString.removingPercentEncoding == "https://fonts.googleapis.com/css2?family=Josefin Sans:wght@600")
            return Data()
        }
        try? await fonts.download(["JosefinSans-SemiBold"])
    }
}
