import PhotoBookCore
import ModelLayer
import PhotoBookRender
import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformTextView = NSTextView
typealias PlatformView = NSView
#else
import UIKit
typealias PlatformTextView = UITextView
typealias PlatformView = UIView
#endif

/// The system's text view on a slot's text. The model owns text and looks:
/// each keystroke goes there as "this in place of that", and the view shows
/// what comes back, set the way it prints.
@MainActor struct RichTextView {
    let slot: TextSlot
    let style: BookStyle
    let renderHeight: Double
    let selection: Range<Int>
    /// The model's undo while typing, looks included.
    let undo: UndoManager
    /// How large a point of the text is on screen.
    var scale = 1.0
    var scrolls = false
    let onInsert: (String, Range<Int>) -> Void
    let onSelect: (Range<Int>) -> Void
    let onToggleBold: () -> Void
    let onToggleItalic: () -> Void
    let onToggleUnderline: () -> Void
    let onEnd: () -> Void
    var onBegin: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeView(_ coordinator: Coordinator) -> TypingHost {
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
        view.allowsUndo = false      // the model has it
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
        return TypingHost(view, scale: scale)
    }

    private func update(_ host: TypingHost, _ coordinator: Coordinator) {
        coordinator.parent = self
        host.scale = scale
        coordinator.show(in: host.text)
    }

    @MainActor final class Coordinator: NSObject {
        var parent: RichTextView
        var storage: NSTextStorage?
        private var shown: (slot: TextSlot, style: BookStyle, renderHeight: Double)?
        /// True while the model's text goes into the view, not the user's into the model.
        private var isShowing = false

        init(_ parent: RichTextView) { self.parent = parent }

        func show(in view: TypingTextView) {
            view.toggleBold = parent.onToggleBold
            view.toggleItalic = parent.onToggleItalic
            view.toggleUnderlined = parent.onToggleUnderline
            view.endTyping = parent.onEnd
            view.typingUndo = parent.undo
            let slot = parent.slot
            guard !view.isComposing, shown.map({ $0.slot != slot || $0.style != parent.style || $0.renderHeight != parent.renderHeight }) ?? true
            else { return }
            let isFirst = shown == nil
            shown = (slot, parent.style, parent.renderHeight)
            isShowing = true
            defer { isShowing = false }
            let (text, markers) = TextTyping.content(of: slot, style: parent.style, renderHeight: parent.renderHeight)
            let storage = view.storage
            // Undo, or the model had it differently.
            let isOther = storage.string != text.string
            storage.beginEditing()
            if isOther {
                storage.setAttributedString(text)
            } else {
                text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
            }
            storage.endEditing()
            (view.markerLayout)?.markers = markers
            // Only now: a text view can't tell where the cursor is while its text changes.
            if isFirst || isOther {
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
    func makeNSView(context: Context) -> TypingHost { makeView(context.coordinator) }
    func updateNSView(_ view: TypingHost, context: Context) { update(view, context.coordinator) }
}

extension RichTextView.Coordinator: NSTextViewDelegate {
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        selected(view.selectedRange())
    }
}
#else
extension RichTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> TypingHost { makeView(context.coordinator) }
    func updateUIView(_ view: TypingHost, context: Context) { update(view, context.coordinator) }
}

extension RichTextView.Coordinator: UITextViewDelegate {
    func textViewDidChangeSelection(_ textView: UITextView) { selected(textView.selectedRange) }
    func textViewDidBeginEditing(_ textView: UITextView) { parent.onBegin() }
}
#endif

/// Shows the text view, which is as large as in print, as large as the page is
/// on screen: at any other size its lines would break and stand differently.
final class TypingHost: PlatformView {
    let text: TypingTextView
    var scale: Double {
        didSet { if scale != oldValue { fit() } }
    }

    init(_ text: TypingTextView, scale: Double) {
        self.text = text
        self.scale = scale
        super.init(frame: .zero)
        #if os(macOS)
        addSubview(text)
        #else
        stage.addSubview(text)
        addSubview(stage)
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if os(macOS)
    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    private func fit() {
        setBoundsSize(NSSize(width: frame.width / scale, height: frame.height / scale))
        text.frame = bounds
    }
    #else
    /// Scaled in place of the text view, which would set its lines to its size on screen.
    private let stage = UIView()

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
    }

    private func fit() {
        stage.bounds.size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        stage.center = CGPoint(x: bounds.midX, y: bounds.midY)
        stage.transform = CGAffineTransform(scaleX: scale, y: scale)
        if text.frame != stage.bounds { text.frame = stage.bounds }
        sharpen(text)
    }

    /// Letters are drawn for their size on screen, not stretched or shrunk to it.
    private func sharpen(_ view: UIView) {
        view.contentScaleFactor = traitCollection.displayScale * scale
        view.subviews.forEach(sharpen)
    }
    #endif
}

/// Takes the keyboard as soon as it is on screen, and pastes text without the
/// looks it had elsewhere.
final class TypingTextView: PlatformTextView {
    var toggleBold: () -> Void = {}
    var toggleItalic: () -> Void = {}
    var toggleUnderlined: () -> Void = {}
    var endTyping: () -> Void = {}
    var typingUndo: UndoManager?

    #if os(macOS)
    var storage: NSTextStorage { textStorage! }
    var markerLayout: MarkerLayoutManager? { layoutManager as? MarkerLayoutManager }
    var isComposing: Bool { hasMarkedText() }
    var selection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // As `undoManager` it would get AppKit's own steps too, letter by letter.
    @objc func undo(_ sender: Any?) { typingUndo?.undo() }
    @objc func redo(_ sender: Any?) { typingUndo?.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let undo = typingUndo, item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let isUndo = item.action == #selector(undo(_:))
        (item as? NSMenuItem)?.title = isUndo ? undo.undoMenuItemTitle : undo.redoMenuItemTitle
        return isUndo ? undo.canUndo : undo.canRedo
    }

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
    override var undoManager: UndoManager? { typingUndo }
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

    /// On the Mac the window's Cancel button does this.
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
        escape.wantsPriorityOverSystemBehavior = true
        return isComposing ? super.keyCommands : (super.keyCommands ?? []) + [escape]
    }

    @objc private func escapePressed() { endTyping() }

    override func toggleBoldface(_ sender: Any?) { toggleBold() }
    override func toggleItalics(_ sender: Any?) { toggleItalic() }
    override func toggleUnderline(_ sender: Any?) { toggleUnderlined() }
    #endif
}

/// Draws the signs of lists, which are not part of the text, and sets lines
/// where they print.
final class MarkerLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<CGRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<CGRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard let storage = textStorage else { return false }
        let line = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var above = 0.0, below = 0.0
        storage.enumerateAttribute(.font, in: line) { font, _, _ in
            guard let font else { return }
            let extent = TextTyping.lineExtent(of: font as! CTFont)
            above = max(above, extent.above)
            below = max(below, extent.below)
        }
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: line.location, length: 0))
        if let style = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle {
            if line.location == paragraph.location, line.location > 0 { above += style.paragraphSpacingBefore }
            below += style.lineSpacing
            if NSMaxRange(line) == NSMaxRange(paragraph) { below += style.paragraphSpacing }
        }
        rect.pointee.size.height = above + below
        used.pointee.size.height = above + below
        baselineOffset.pointee = above
        return true
    }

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
            // Set as in print, like the page itself.
            let printHeight = editor.preset.trimSize.height * 72
            // Never 0: a page has no size for a moment while the keyboard comes or goes.
            let scale = max(renderHeight / printHeight, 0.001)
            let frame = TextTyping.frame(of: slot, in: CGSize(width: size.width / scale, height: size.height / scale), style: style,
                                         renderHeight: printHeight)
            RichTextView(slot: slot, style: style, renderHeight: printHeight, editor: editor, typing: typing, scale: scale)
                .frame(width: frame.width * scale, height: frame.height * scale)
                .offset(x: frame.minX * scale, y: frame.minY * scale)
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
    init(slot: TextSlot, style: BookStyle, renderHeight: Double, editor: BookEditorModel, typing: Typing,
         scale: Double = 1, scrolls: Bool = false, onBegin: @escaping () -> Void = {}) {
        self.init(slot: slot, style: style, renderHeight: renderHeight, selection: typing.selection, undo: typing.undo, scale: scale, scrolls: scrolls,
                  onInsert: { editor.insertText($0, in: $1) }, onSelect: { editor.selectText($0) },
                  onToggleBold: { editor.toggleBold(in: style) }, onToggleItalic: { editor.toggleItalic(in: style) },
                  onToggleUnderline: { editor.changeFormat { $0.isUnderlined = $0.isUnderlined != true } }, onEnd: { editor.endTextEditing() }, onBegin: onBegin)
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
