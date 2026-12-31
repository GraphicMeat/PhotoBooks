import SwiftUI

extension View {
    /// Focus rings show only while the person moves with the Tab key. With
    /// macOS "Keyboard navigation" on, a click moves focus too and would leave
    /// a ring behind. Put it on the root of each window; sheets inherit it.
    public func focusRingsOnlyForKeyboard() -> some View {
        #if os(macOS)
        modifier(KeyboardOnlyFocusRings())
        #else
        self
        #endif
    }

    /// The focus ring follows `shape` instead of the control's rectangle.
    public func focusRingShape(_ shape: some Shape) -> some View {
        #if os(macOS)
        contentShape(.focusEffect, shape)
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct KeyboardOnlyFocusRings: ViewModifier {
    func body(content: Content) -> some View {
        content.focusEffectDisabled(!FocusRingVisibility.shared.isVisible)
    }
}

@MainActor @Observable
final class FocusRingVisibility {
    static let shared = FocusRingVisibility()
    private(set) var isVisible = false

    init() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated { self.update(for: event) }
            return event
        }
    }

    func update(for event: NSEvent) {
        let tab: UInt16 = 48
        if event.type != .keyDown {
            if isVisible { isVisible = false }
        } else if event.keyCode == tab, !isVisible {
            isVisible = true
            // Draw it now: a control that gets focus while rings are off stays without one.
            NSApp.windows.forEach { $0.contentView?.layoutSubtreeIfNeeded() }
            CATransaction.flush()
        }
    }
}
#endif
