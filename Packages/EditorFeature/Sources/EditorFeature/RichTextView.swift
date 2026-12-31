import PhotoBookCore
import ModelLayer
import PhotoBookRender
import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformTextView = NSTextView
#else
import UIKit
typealias PlatformTextView = UITextView
#endif

/// The system's text view on a slot's text. The model owns text and looks:
/// each keystroke goes there as "this in place of that", and the view shows
/// what comes back, set the way it prints.
@MainActor struct RichTextView {
    let slot: TextSlot
    let style: BookStyle
    let renderHeight: Double
    let selection: Range<Int>
    var scrolls = false
    let onInsert: (String, Range<Int>) -> Void
    let onSelect: (Range<Int>) -> Void
    let onToggleBold: () -> Void
    let onToggleItalic: () -> Void
    let onToggleUnderline: () -> Void
    var onBegin: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeView(_ coordinator: Coordinator) -> TypingTextView {
        let storage = NSTextStorage(), layout = MarkerLayoutManager(), container = NSTextContainer()
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.size = CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = TypingTextView(frame: .zero, textContainer: container)
        #if os(macOS)
        // A text view made with its container leaves the storage to its maker.
        coordinator.storage = storage
        view.textContainerInset = .zero
        view.drawsBackground = false
        view.allowsUndo = true
        view.focusRingType = .none
        view.setAccessibilityIdentifier("text-editor-field")
        #else
        view.textContainerInset = .zero
        view.backgroundColor = .clear
        view.isScrollEnabled = scrolls
        view.accessibilityIdentifier = "text-editor-field"
        #endif
        view.delegate = coordinator
        coordinator.show(in: view)
        storage.delegate = coordinator
        return view
    }

    private func update(_ view: TypingTextView, _ coordinator: Coordinator) {
        coordinator.parent = self
        coordinator.show(in: view)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: RichTextView
        var storage: NSTextStorage?
        private var shown: (slot: TextSlot, style: BookStyle, renderHeight: Double)?
        /// True while the model's text goes into the view, not the user's into the model.
        private var isShowing = false
        /// Undo inside the text while typing; the book's own undo has it as one step.
        let undo = UndoManager()
        /// Where the last edit left the cursor.
        fileprivate var editEnd: Int?

        init(_ parent: RichTextView) { self.parent = parent }

        func show(in view: TypingTextView) {
            view.toggleBold = parent.onToggleBold
            view.toggleItalic = parent.onToggleItalic
            view.toggleUnderlined = parent.onToggleUnderline
            let slot = parent.slot
            guard !view.isComposing, shown.map({ $0.slot != slot || $0.style != parent.style || $0.renderHeight != parent.renderHeight }) ?? true
            else { return }
            let isFirst = shown == nil
            shown = (slot, parent.style, parent.renderHeight)
            isShowing = true
            defer { isShowing = false }
            let (text, markers) = TextTyping.content(of: slot, style: parent.style, renderHeight: parent.renderHeight)
            let storage = view.storage
            storage.beginEditing()
            if storage.string != text.string {
                storage.setAttributedString(text)
                undo.removeAllActions()
            } else {
                text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
            }
            storage.endEditing()
            (view.markerLayout)?.markers = markers
            if isFirst {
                view.selection = NSRange(parent.selection)
            }
            // The look of the cursor, and of the first letter in an empty box.
            var sample = slot
            if text.length == 0 { sample.text.string = "x" }
            let at = max(0, min(view.selection.location, sample.text.string.utf16.count) - 1)
            view.typingAttributes = TextTyping.content(of: sample, style: parent.style, renderHeight: parent.renderHeight)
                .text.attributes(at: at, effectiveRange: nil)
        }

        fileprivate func selected(_ range: NSRange) {
            guard !isShowing, let range = Range(range) else { return }
            parent.onSelect(range)
        }

        fileprivate func edited(_ storage: NSTextStorage, _ range: NSRange, _ delta: Int) {
            guard !isShowing else { return }
            editEnd = NSMaxRange(range)
            parent.onInsert((storage.string as NSString).substring(with: range),
                            range.location..<(range.location + range.length - delta))
        }
    }
}

extension RichTextView.Coordinator: @preconcurrency NSTextStorageDelegate {
    #if os(macOS)
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
                     changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) { edited(textStorage, editedRange, delta) }
    }
    #else
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange,
                     changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) { edited(textStorage, editedRange, delta) }
    }
    #endif
}

#if os(macOS)
extension RichTextView: NSViewRepresentable {
    func makeNSView(context: Context) -> TypingTextView { makeView(context.coordinator) }
    func updateNSView(_ view: TypingTextView, context: Context) { update(view, context.coordinator) }
}

extension RichTextView.Coordinator: NSTextViewDelegate {
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        // The text view would undo all that was ever typed as one step.
        if view.selectedRange() != NSRange(location: editEnd ?? -1, length: 0) { view.breakUndoCoalescing() }
        selected(view.selectedRange())
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }
}
#else
extension RichTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> TypingTextView { makeView(context.coordinator) }
    func updateUIView(_ view: TypingTextView, context: Context) { update(view, context.coordinator) }
    /// The box's size: by itself a text view that doesn't scroll is as wide as its longest line.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TypingTextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

extension RichTextView.Coordinator: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) { selected(textView.selectedRange) }
    func textViewDidBeginEditing(_ textView: UITextView) { parent.onBegin() }
}
#endif

/// Takes the keyboard as soon as it is on screen, and pastes text without the
/// looks it had elsewhere.
final class TypingTextView: PlatformTextView {
    var toggleBold: () -> Void = {}
    var toggleItalic: () -> Void = {}
    var toggleUnderlined: () -> Void = {}

    #if os(macOS)
    var storage: NSTextStorage { textStorage! }
    var markerLayout: MarkerLayoutManager? { layoutManager as? MarkerLayoutManager }
    var isComposing: Bool { hasMarkedText() }
    var selection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(self)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "b": toggleBold(); return true
            case "i": toggleItalic(); return true
            case "u": toggleUnderlined(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    #else
    var storage: NSTextStorage { textStorage }
    var markerLayout: MarkerLayoutManager? { layoutManager as? MarkerLayoutManager }
    var isComposing: Bool { markedTextRange != nil }
    var selection: NSRange {
        get { selectedRange }
        set { selectedRange = newValue }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.becomeFirstResponder() } }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        [#selector(toggleBoldface(_:)), #selector(toggleItalics(_:)), #selector(toggleUnderline(_:))].contains(action)
            || super.canPerformAction(action, withSender: sender)
    }

    override func toggleBoldface(_ sender: Any?) { toggleBold() }
    override func toggleItalics(_ sender: Any?) { toggleItalic() }
    override func toggleUnderline(_ sender: Any?) { toggleUnderlined() }
    #endif
}

/// Draws the signs of lists, which are not part of the text.
final class MarkerLayoutManager: NSLayoutManager {
    var markers: [TextTyping.Marker] = [] {
        didSet {
            guard let storage = textStorage else { return }
            invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        for marker in markers where marker.location < (textStorage?.length ?? 0) {
            let glyph = glyphIndexForCharacter(at: marker.location)
            guard glyphsToShow.contains(glyph) else { continue }
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), start = location(forGlyphAt: glyph)
            #if os(macOS)
            let ascent = (marker.sign.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.ascender ?? 0
            #else
            let ascent = (marker.sign.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.ascender ?? 0
            #endif
            marker.sign.draw(at: CGPoint(x: origin.x + line.minX + start.x - marker.gap, y: origin.y + line.minY + start.y - ascent))
        }
    }
}

/// The text of the box being typed in, standing on the page where it prints.
struct PageTextEditor: View {
    let editor: BookEditorModel
    let style: BookStyle
    let slot: TextSlot
    let size: CGSize
    let renderHeight: Double

    var body: some View {
        if let typing = editor.typing {
            let slot = slot.typed(typing.text)
            let frame = TextTyping.frame(of: slot, in: size, style: style, renderHeight: renderHeight)
            RichTextView(slot: slot, style: style, renderHeight: renderHeight, editor: editor, selection: typing.selection)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
                .id(slot.id)
        }
    }
}

extension TextSlot {
    func typed(_ text: StyledText) -> TextSlot {
        var slot = self
        slot.text = text
        return slot
    }
}

extension RichTextView {
    init(slot: TextSlot, style: BookStyle, renderHeight: Double, editor: BookEditorModel, selection: Range<Int>,
         scrolls: Bool = false, onBegin: @escaping () -> Void = {}) {
        self.init(slot: slot, style: style, renderHeight: renderHeight, selection: selection, scrolls: scrolls,
                  onInsert: { editor.insertText($0, in: $1) }, onSelect: { editor.selectText($0) },
                  onToggleBold: { editor.toggleBold(in: style) }, onToggleItalic: { editor.toggleItalic(in: style) },
                  onToggleUnderline: { editor.changeFormat { $0.isUnderlined = $0.isUnderlined != true } }, onBegin: onBegin)
    }
}

extension BookEditorModel {
    // The font may be bold or italic by itself, so what shows is what toggles.
    func toggleBold(in style: BookStyle) {
        let isOn = TextTyping.font(of: selectedFormat, style: style).isBold
        changeFormat { $0.isBold = !isOn }
    }

    func toggleItalic(in style: BookStyle) {
        let isOn = TextTyping.font(of: selectedFormat, style: style).isItalic
        changeFormat { $0.isItalic = !isOn }
    }
}
