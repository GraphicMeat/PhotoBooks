import CoreGraphics
import SwiftUI
import Testing
@testable import ExportFeature

/// Two buttons, 100 and 140 wide, 30 tall: the row is 100 + 12 + 140 = 252.
/// Given less width a button wraps its label and grows taller, the way a
/// real button does: half the width, twice the height.
@Suite struct ExportFooterLayoutTests {
    private let ideal = [CGSize(width: 100, height: 30), CGSize(width: 140, height: 30)]
    private let minimum: CGFloat = 40

    private func size(_ proposed: CGFloat?) -> CGSize {
        ExportFooterLayout.size(proposedWidth: proposed, ideal: ideal, spacing: 12, lineSpacing: 8) { index, width in
            let full = ideal[index]
            let w = min(full.width, max(width, minimum))
            return CGSize(width: w, height: full.height * (full.width / w).rounded(.up))
        }
    }

    @Test func fitsInOneRowAtTheRowsWidth() {
        #expect(size(400) == CGSize(width: 252, height: 30))
        #expect(size(252) == CGSize(width: 252, height: 30))
        // Rounding of the proposal does not stack a row that fits.
        #expect(size(251.5) == CGSize(width: 252, height: 30))
    }

    @Test func stacksWhenTheRowIsTooWide() {
        // 120 wide: the 100 button keeps one line, the 140 one wraps to two.
        #expect(size(120) == CGSize(width: 120, height: 30 + 8 + 60))
    }

    @Test func zeroWidthGivesTheNarrowestStackNotZeroOrInfinite() {
        let zero = size(0)
        // Each button at its 40-point minimum: 3 and 4 lines.
        #expect(zero == CGSize(width: 40, height: 90 + 8 + 120))
        #expect(size(-5) == zero)
    }

    @Test func infiniteOrUnspecifiedWidthGivesTheRow() {
        #expect(size(.infinity) == CGSize(width: 252, height: 30))
        #expect(size(nil) == CGSize(width: 252, height: 30))
        #expect(size(.nan) == CGSize(width: 252, height: 30))
    }

    @Test func clampedWidth() {
        #expect(ExportFooterLayout.width(proposed: .infinity, row: 252) == 252)
        #expect(ExportFooterLayout.width(proposed: nil, row: 252) == 252)
        #expect(ExportFooterLayout.width(proposed: 0, row: 252) == 0)
        #expect(ExportFooterLayout.width(proposed: 1000, row: 252) == 252)
        #expect(ExportFooterLayout.width(proposed: 200, row: 252) == 200)
    }

    #if os(macOS)
    /// The real layout with real views: SwiftUI's own proposals.
    @MainActor @Test func realViewsNeverReportAnInfiniteOrZeroSize() {
        let host = NSHostingController(rootView: ExportFooterLayout {
            Color.red.frame(width: 100, height: 30)
            Color.blue.frame(width: 140, height: 30)
        })
        // SwiftUI's own arithmetic leaves float noise: compare to a point.
        func near(_ size: CGSize, _ width: CGFloat, _ height: CGFloat) -> Bool {
            abs(size.width - width) < 0.5 && abs(size.height - height) < 0.5
        }
        let wide = host.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity))
        #expect(near(wide, 252, 30), "\(wide)")
        let roomy = host.sizeThatFits(in: CGSize(width: 1000, height: 1000))
        #expect(near(roomy, 252, 30), "\(roomy)")
        // Too narrow for the row: a stack as wide as the wider button.
        let narrow = host.sizeThatFits(in: CGSize(width: 120, height: 1000))
        #expect(near(narrow, 140, 30 + 8 + 30), "\(narrow)")
        let zero = host.sizeThatFits(in: CGSize(width: 0, height: 1000))
        #expect(near(zero, 140, 30 + 8 + 30), "\(zero)")
    }
    #endif
}
