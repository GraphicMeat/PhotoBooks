import PhotoBookCore
import Testing
@testable import SetupFeature

/// New design without a picture? See TemplatePicturesTests in PhotoBookRender.
@Test(arguments: StarterTemplate.all.map(\.id)) @MainActor
func everyDesignHasAPicture(id: String) {
    #expect(TemplatePicker.picture(of: StarterTemplate.all.first { $0.id == id }!) != nil)
}
