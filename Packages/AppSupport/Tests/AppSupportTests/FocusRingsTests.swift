#if os(macOS)
import SwiftUI
import Testing
@testable import AppSupport

@MainActor @Suite(.serialized) struct FocusRingsTests {
    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func click() throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func ringsShowAfterTabAndGoAwayOnClick() throws {
        _ = NSApplication.shared
        let rings = FocusRingVisibility()
        #expect(!rings.isVisible)
        try rings.update(for: key(0, "a"))
        #expect(!rings.isVisible)
        try rings.update(for: key(48, "\t"))
        #expect(rings.isVisible)
        try rings.update(for: key(49, " "))
        #expect(rings.isVisible)
        try rings.update(for: click())
        #expect(!rings.isVisible)
    }

    @Test func aWindowAndItsSheetFollowTheKeyboard() async throws {
        _ = NSApplication.shared
        let seen = Seen()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: Screen(seen: seen).focusRingsOnlyForKeyboard())
        window.orderFront(nil)
        defer {
            window.sheets.forEach { window.endSheet($0) }
            window.close()
        }

        try FocusRingVisibility.shared.update(for: click())
        try await seen.wait(for: ["window": false, "sheet": false])
        try FocusRingVisibility.shared.update(for: key(48, "\t"))
        // At once: the same Tab press moves focus right after this.
        #expect(seen.rings == ["window": true, "sheet": true])
        try FocusRingVisibility.shared.update(for: click())
        try await seen.wait(for: ["window": false, "sheet": false])
    }

    @MainActor private final class Seen {
        var rings: [String: Bool] = [:]

        func wait(for expected: [String: Bool]) async throws {
            for _ in 0..<100 where rings != expected { try await Task.sleep(for: .milliseconds(50)) }
            #expect(rings == expected)
        }
    }

    private struct Screen: View {
        let seen: Seen
        var body: some View {
            Probe(name: "window", seen: seen)
                .sheet(isPresented: .constant(true)) { Probe(name: "sheet", seen: seen) }
        }
    }

    private struct Probe: View {
        let name: String
        let seen: Seen
        @Environment(\.isFocusEffectEnabled) private var isEnabled
        var body: some View {
            Color.clear.frame(width: 100, height: 100)
                .onChange(of: isEnabled, initial: true) { seen.rings[name] = isEnabled }
        }
    }
}
#endif
