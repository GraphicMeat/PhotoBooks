import Testing
@testable import AppSupport

@Suite struct GraphicMeatBrandTests {
    @Test func discordInviteIsTheGraphicMeatServer() {
        #expect(GraphicMeatBrand.discordURL.absoluteString == "https://discord.com/invite/3GB62ethD8")
    }
}
