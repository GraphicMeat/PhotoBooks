import Foundation
import Testing
@testable import AppSupport

@Suite struct FontCatalogTests {

    @Test func familiesAreNonEmptyAndSorted() {
        let families = FontCatalog.families()
        #expect(!families.isEmpty)
        let names = families.map(\.displayName)
        #expect(names == names.sorted())
    }

    @Test func everyFamilyCarriesAPostScriptName() {
        #expect(FontCatalog.families().allSatisfy { !$0.postScriptName.isEmpty })
    }

    @Test func helveticaIsAvailableOnApplePlatforms() {
        #expect(FontCatalog.families().contains { $0.displayName == "Helvetica" })
    }

    @Test(arguments: ["Palatino": "Palatino-Roman", "Georgia": "Georgia", "Baskerville": "Baskerville"])
    func aFamilyStandsForItsRegularFont(family: String, regular: String) {
        #expect(FontCatalog.families().first { $0.displayName == family }?.postScriptName == regular)
    }

    @Test func aFontOutsideTheListGetsItsOwnEntry() {
        let all = FontCatalog.families()
        #expect(FontCatalog.families(including: "Palatino-BoldItalic").last?.postScriptName == "Palatino-BoldItalic")
        #expect(FontCatalog.families(including: "") == all)
        #expect(FontCatalog.families(including: all[0].postScriptName) == all)
    }
}
