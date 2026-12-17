import Foundation
import Testing
@testable import ExportFeature

@Suite struct TipTierTests {
    @Test func productIDsMatchAppStoreConnect() {
        #expect(TipTier.coffee.productID == "com.graphicMeat.PhotoBooks.tip.coffee")
        #expect(TipTier.burger.productID == "com.graphicMeat.PhotoBooks.tip.burger")
        #expect(TipTier.steak.productID == "com.graphicMeat.PhotoBooks.tip.steak")
        #expect(TipTier.bbq.productID == "com.graphicMeat.PhotoBooks.tip.bbq")
        #expect(TipTier.brisket.productID == "com.graphicMeat.PhotoBooks.tip.brisket")
        #expect(TipTier.feast.productID == "com.graphicMeat.PhotoBooks.tip.feast")
        #expect(TipTier.allProductIDs == TipTier.allCases.map(\.productID))
    }

    @Test func tierRoundTripsThroughProductID() {
        for tier in TipTier.allCases {
            #expect(TipTier.tier(for: tier.productID) == tier)
        }
        #expect(TipTier.tier(for: "com.graphicMeat.PhotoBooks.tip.tofu") == nil)
        #expect(TipTier.tier(for: "") == nil)
    }

    @Test func tiersAreOrderedCheapestFirst() {
        #expect(TipTier.allCases == [.coffee, .burger, .steak, .bbq, .brisket, .feast])
    }

    @Test func everyTierHasATitle() {
        for tier in TipTier.allCases {
            #expect(!tier.title.isEmpty)
        }
    }

    @Test func storeKitConfigurationListsEveryTier() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/PhotoBooks.storekit")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let products = try #require(json?["products"] as? [[String: Any]])
        // The book packs sit next to the tips until the tips are removed.
        #expect(products.compactMap { $0["productID"] as? String }.filter { $0.contains(".tip.") }
            == TipTier.allProductIDs)
    }
}

@Suite struct SupportInfoPlistTests {
    private func plist(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/\(name)")
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(object as? [String: Any])
    }

    private func schemes(_ plist: [String: Any]) -> [String] {
        (plist["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    }

    @Test func appStoreBuildKeepsFinishedTipsInTransactionHistory() throws {
        #expect(try plist("Info.plist")["SKIncludeConsumableInAppPurchaseHistory"] as? Bool == true)
    }

    @Test func onlyTheDirectBuildAcceptsTheDonationLink() throws {
        #expect(schemes(try plist("Info-Direct.plist")) == ["photobooks"])
        #expect(schemes(try plist("Info.plist")).isEmpty)
    }
}
