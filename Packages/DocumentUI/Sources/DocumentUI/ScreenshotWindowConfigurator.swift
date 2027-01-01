#if os(macOS) && DEBUG
import AppKit
import SwiftUI

/// Makes App Store screenshot captures deterministic without changing normal
/// app windows. `-ScreenshotMode YES` fixes the content area at 1440 x 900
/// points and forces one consistent appearance; on a Retina display that is the App
/// Store's accepted 2880 x 1800 pixel size.
///
/// `-MarketingWindow YES` only makes the whole window, title bar included, exactly
/// 1440 x 900 points near the top left. A UI test cannot drag it to an exact size on
/// macOS 27, where a resize loses the first step of the mouse.
struct ScreenshotWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        if UserDefaults.standard.bool(forKey: "MarketingWindow") {
            DispatchQueue.main.async { placeForMarketing(view.window) }
        }
        guard UserDefaults.standard.bool(forKey: "ScreenshotMode") else { return view }
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard UserDefaults.standard.bool(forKey: "ScreenshotMode") else { return }
        DispatchQueue.main.async { configure(view.window) }
    }

    private func placeForMarketing(_ window: NSWindow?) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        window.setFrame(NSRect(x: screen.frame.minX + 60, y: screen.frame.maxY - 50 - 900, width: 1440, height: 900),
                        display: true)
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.titleVisibility = .visible
    }
}
#endif
