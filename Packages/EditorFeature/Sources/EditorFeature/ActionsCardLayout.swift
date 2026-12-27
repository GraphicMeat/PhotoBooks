import SwiftUI

/// Places a floating actions card next to the selected slot: above it, below
/// when there is no room above, and always inside the canvas. On a photo that
/// fills the canvas (a cover, or any photo zoomed in) the card overlaps it.
struct ActionsCardLayout: Layout {
    /// The selected slot, in this layout's coordinates.
    let slot: CGRect

    static func origin(slot: CGRect, card: CGSize, in canvas: CGSize) -> CGPoint {
        let clearance: CGFloat = 22 // keeps the slot's resize handles free
        let margin: CGFloat = 8
        let above = slot.minY - clearance - card.height
        let y = above >= margin ? above : slot.maxY + clearance
        return CGPoint(
            x: max(margin, min(slot.midX - card.width / 2, canvas.width - card.width - margin)),
            y: max(margin, min(y, canvas.height - card.height - margin)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for card in subviews {
            let origin = Self.origin(slot: slot, card: card.sizeThatFits(.unspecified), in: bounds.size)
            card.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                       anchor: .topLeading, proposal: .unspecified)
        }
    }
}
