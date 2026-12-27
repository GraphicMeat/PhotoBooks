import CoreGraphics
import Testing
@testable import EditorFeature

@Suite struct ActionsCardPlacementTests {
    private let canvas = CGSize(width: 849, height: 600)
    private let card = CGSize(width: 260, height: 80)

    private func frame(_ slot: CGRect, card: CGSize? = nil) -> CGRect {
        let card = card ?? self.card
        return CGRect(origin: ActionsCardLayout.origin(slot: slot, card: card, in: canvas), size: card)
    }

    @Test func sitsAboveThePhotoWhenThereIsRoom() {
        let slot = CGRect(x: 300, y: 200, width: 200, height: 150)
        #expect(frame(slot).maxY < slot.minY)
        #expect(frame(slot).midX == slot.midX)
    }

    @Test func sitsBelowAPhotoNearTheTop() {
        let slot = CGRect(x: 300, y: 20, width: 200, height: 150)
        #expect(frame(slot).minY > slot.maxY)
    }

    /// The front cover of the bug report first, then zoomed-in and scrolled-away photos.
    @Test(arguments: [
        CGRect(x: 432, y: 32, width: 379, height: 536),
        CGRect(x: -500, y: -500, width: 2000, height: 2000),
        CGRect(x: 0, y: 200, width: 40, height: 40),
        CGRect(x: 820, y: 200, width: 40, height: 40),
        CGRect(x: 300, y: -900, width: 200, height: 150),
        CGRect(x: 300, y: 1500, width: 200, height: 150)
    ])
    func staysInsideTheCanvas(_ slot: CGRect) {
        #expect(CGRect(origin: .zero, size: canvas).contains(frame(slot)))
    }

    @Test func aCardWiderThanTheCanvasKeepsItsStartVisible() {
        let wide = CGSize(width: 1000, height: 80)
        #expect(frame(CGRect(x: 300, y: 200, width: 200, height: 150), card: wide).minX >= 0)
    }
}
