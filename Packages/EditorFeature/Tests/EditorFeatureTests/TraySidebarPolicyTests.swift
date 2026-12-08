import Testing
@testable import EditorFeature

/// Sidebar + spread + tray inspector need about 1000 pt side by side; on a
/// narrower regular-width window (iPhone Duo inner display, iPad portrait)
/// the inspector overlaid and clipped the spread instead.
@Suite struct TraySidebarPolicyTests {

    @Test(arguments: [951.0, 834.0, 700.0])
    func narrowWindowGivesTheSidebarUpWhileTheTrayIsOpen(width: Double) {
        #expect(TraySidebarPolicy.hidesSidebar(trayOpen: true, width: width))
    }

    @Test(arguments: [1032.0, 1376.0])
    func wideWindowKeepsTheSidebarBesideTheTray(width: Double) {
        #expect(!TraySidebarPolicy.hidesSidebar(trayOpen: true, width: width))
    }

    @Test func unmeasuredWidthKeepsTheSidebar() {
        #expect(!TraySidebarPolicy.hidesSidebar(trayOpen: true, width: 0))
    }

    @Test func closedTrayNeverHidesTheSidebar() {
        #expect(!TraySidebarPolicy.hidesSidebar(trayOpen: false, width: 600))
    }
}
