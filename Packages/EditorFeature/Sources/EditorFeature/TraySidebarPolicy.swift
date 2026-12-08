import CoreGraphics

/// Regular-width iOS editor: page sidebar, spread and photo-tray inspector
/// need about 1000 pt side by side. Narrower (iPhone Duo inner display, iPad
/// portrait) the inspector overlaid the spread, dimmed and clipped it, so the
/// sidebar steps aside while the tray is open.
enum TraySidebarPolicy {
    static let widthForAllColumns: CGFloat = 1000

    /// `width` 0 = not measured yet: keep the sidebar rather than flicker it.
    static func hidesSidebar(trayOpen: Bool, width: CGFloat) -> Bool {
        trayOpen && width > 0 && width < widthForAllColumns
    }
}

/// Last measured editor width, held outside SwiftUI's observation.
final class EditorWidth {
    var value: CGFloat = 0
}
