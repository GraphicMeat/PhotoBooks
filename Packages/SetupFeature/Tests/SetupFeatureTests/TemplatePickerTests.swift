import Foundation
import PhotoBookCore
import Testing
@testable import SetupFeature

/// New design without a picture? See TemplatePicturesTests in PhotoBookRender.
@Test(arguments: StarterTemplate.all.map(\.id)) @MainActor
func everyDesignHasAPicture(id: String) {
    #expect(TemplatePicker.picture(of: StarterTemplate.all.first { $0.id == id }!) != nil)
}

@Test @MainActor func licenseNoteLinksToFontsAndLicense() throws {
    let note = try #require(FontNotice.license(of: ["Anton-Regular", "LibreFranklin-Regular", "Georgia"]))
    #expect(note.runs.compactMap(\.link?.absoluteString) == [
        "https://fonts.google.com/specimen/Anton", "https://fonts.google.com/specimen/Libre+Franklin",
        "https://openfontlicense.org/open-font-license-official-text/"])
    #expect(FontNotice.license(of: ["Georgia"]) == nil)
}
