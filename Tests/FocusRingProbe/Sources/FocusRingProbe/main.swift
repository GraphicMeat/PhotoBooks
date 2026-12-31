// Temporary: pictures of focus rings in a window and its sheet.
// Usage: FocusRingProbe <before|after> <picture folder>
import AppKit
import AppSupport
import SwiftUI

let isAfter = CommandLine.arguments[1] == "after"
let folder = URL(fileURLWithPath: CommandLine.arguments[2])
var frames: [String: CGRect] = [:]

struct Capsules: View {
    @State var hex = "none"
    func color(_ name: String) -> some View {
        Button { hex = name } label: {
            let label = HStack { Circle().stroke(.gray).frame(width: 22, height: 22); Text(name) }
                .padding(.horizontal, 14).padding(.vertical, 8).contentShape(.capsule)
            Group { if isAfter { label.focusRingShape(.capsule) } else { label } }
                .overlay { Capsule().stroke(hex == name ? Color.green : .gray, lineWidth: 2) }
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames[name] = $0 }
    }
    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 16) { color("White"); color("Black") }
            Button {} label: {
                let card = Text("Card").frame(width: 160, height: 70)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                Group { if isAfter { card.focusRingShape(.rect(cornerRadius: 16)) } else { card } }
                    .overlay { RoundedRectangle(cornerRadius: 16).stroke(.gray) }
            }.buttonStyle(.plain)
            Button("Next") {}.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }.padding(40).frame(width: 400, height: 320)
    }
}

struct Root: View {
    var body: some View {
        let content = Color.gray.frame(width: 600, height: 500).sheet(isPresented: .constant(true)) { Capsules() }
        if isAfter { content.focusRingsOnlyForKeyboard() } else { content }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.appearance = NSAppearance(named: .darkAqua)
let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
window.contentViewController = NSHostingController(rootView: Root())

func picture(_ name: String, _ target: NSWindow) {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
    let image = symbol.flatMap { unsafeBitCast($0, to: Capture.self)(.null, 8, UInt32(target.windowNumber), 1)?.takeRetainedValue() }
    print(name, "keyboard navigation:", app.isFullKeyboardAccessEnabled, "active:", app.isActive, "key:", target.isKeyWindow,
          "first responder:", target.firstResponder.map { String(describing: type(of: $0)) } ?? "none", "picture:", image != nil)
    guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
    try! data.write(to: folder.appendingPathComponent("\(CommandLine.arguments[1])-\(name).png"))
}

func press(_ code: UInt16, _ text: String, _ target: NSWindow) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        app.postEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: target.windowNumber, context: nil, characters: text,
                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!, atStart: false)
    }
}

func click(_ name: String, _ target: NSWindow) {
    let frame = frames[name]!
    let point = NSPoint(x: frame.midX, y: target.contentView!.bounds.height - frame.midY)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        app.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: target.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
    }
}

Task { @MainActor in
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    try await Task.sleep(for: .seconds(3))
    let sheet = window.attachedSheet!
    picture("1-open", sheet)
    click("White", sheet); try await Task.sleep(for: .seconds(1)); picture("2-white-clicked", sheet)
    for step in 1...4 { press(48, "\t", sheet); try await Task.sleep(for: .seconds(1)); picture("3-tab-\(step)", sheet) }
    click("Black", sheet); try await Task.sleep(for: .seconds(1)); picture("4-black-clicked", sheet)
    exit(0)
}
app.run()
