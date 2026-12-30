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

    /// Picking a family gives its regular face, not a bold or slanted one that
    /// comes first in the list.
    @Test(arguments: ["Avenir Next", "Bodoni 72 Oldstyle", "Futura", "Helvetica", "Palatino", "Times New Roman"])
    func familiesStandForTheirRegularFace(name: String) throws {
        let family = try #require(FontCatalog.families().first { $0.displayName == name })
        for face in ["Bold", "Black", "Heavy", "Ital", "Obli", "Condensed", "Light"] {
            #expect(!family.postScriptName.contains(face), "\(family.postScriptName)")
        }
    }
}
