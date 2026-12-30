import Foundation
import PhotoBookCore
import Testing
@testable import PhotoBookRender

@Suite struct TextMeasureTests {
    /// The layout must believe what the overflow warning will say.
    @Test func measuredHeightIsWhereTheWarningStarts() {
        let trim = PresetLibrary.preset(id: "blurb-standard-landscape")!.trimSize
        var slot = TextSlot(frame: NormRect(x: 0.1, y: 0.1, width: 0.4, height: 0.5),
                            text: StyledText(string: Array(repeating: "Roads and rides", count: 40).joined(separator: " "),
                                             style: TextRole.body.style(pageHeight: trim.height)), isTopAligned: true)
        slot.frame.height = TextMeasure.height(of: slot, width: 0.4, trimSize: trim, style: .standard)
        #expect(!Preflight.textOverflows(slot, trimSize: trim, style: .standard))
        slot.frame.height -= 2 / (trim.height * 72)
        #expect(Preflight.textOverflows(slot, trimSize: trim, style: .standard))
    }
}
