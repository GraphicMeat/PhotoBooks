import Testing
@testable import AppSupport

@Suite struct FontFacesTests {
    @Test func aFamilyListsItsFacesFromLightToHeavy() throws {
        let faces = FontCatalog.faces(of: "Baskerville-Bold"), names = faces.map(\.postScriptName)
        #expect(names.contains("Baskerville") && names.contains("Baskerville-BoldItalic"))
        #expect(try #require(names.firstIndex(of: "Baskerville")) < (try #require(names.firstIndex(of: "Baskerville-Bold"))))
        #expect(faces.first { $0.postScriptName == "Baskerville-BoldItalic" }.map { $0.isBold && $0.isItalic } == true)
        #expect(FontCatalog.family(of: "Baskerville-Bold", in: FontCatalog.families())?.displayName == "Baskerville")
    }
}
