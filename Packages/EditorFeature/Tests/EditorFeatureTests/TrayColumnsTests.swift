import CoreGraphics
import Testing
@testable import EditorFeature

@Suite struct TrayColumnsTests {
    @Test func everyPhotoLandsInExactlyOneColumn() {
        let grid = TrayColumns(aspectRatios: (0..<2000).map { 0.5 + Double($0 % 5) * 0.4 }, width: 224)
        #expect(grid.columns.count == 2)
        #expect(grid.columnWidth == 108)
        #expect(grid.columns.flatMap { $0 }.sorted() == Array(0..<2000))
        #expect(grid.columns.allSatisfy { $0 == $0.sorted() })
    }

    @Test func theNextPhotoGoesToTheShortestColumn() {
        // A tall photo first: the next two both fit beside it.
        let grid = TrayColumns(aspectRatios: [0.5, 1.5, 1.5, 1], width: 224)
        #expect(grid.columns == [[0], [1, 2, 3]] || grid.columns == [[0, 3], [1, 2]])
        #expect(grid.height(of: 0) == 216)
        #expect(grid.columns[1].prefix(2) == [1, 2])
    }

    @Test(arguments: [CGFloat.infinity, .nan, -20, 0])
    func anOddWidthGivesOneColumn(_ width: CGFloat) {
        let grid = TrayColumns(aspectRatios: [1, 1], width: width)
        #expect(grid.columns == [[0, 1]])
        #expect(grid.columnWidth == 82)
    }

    @Test func brokenAspectRatiosStaySane() {
        let grid = TrayColumns(aspectRatios: [0, .nan, 100, 0.001], width: 82)
        #expect((0..<4).map(grid.height(of:)) == [82, 82, 20.5, 328])
        #expect(TrayColumns(aspectRatios: [], width: 224).columns == [[]])
    }
}
