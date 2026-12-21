import SwiftUI

/// Names the sequence without implying that later steps can be opened early.
struct ExportStepTracker: View {
    let titles: [String]
    let current: Int
    var failed = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(titles.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 8) {
                    Capsule()
                        .fill(index == current && failed ? Color.red
                              : index <= current ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(height: 3)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if index < current {
                            Image(systemName: "checkmark")
                        } else if index == current && failed {
                            Image(systemName: "exclamationmark.circle")
                        } else {
                            Text("\(index + 1)").monospacedDigit()
                        }
                        Text(titles[index])
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Large text on iPhone: shrink a step name, never break it mid-word.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .font(.caption.weight(index == current ? .semibold : .regular))
                    .foregroundStyle(index == current ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(current + 1) of \(titles.count): \(titles[current])", bundle: .module))
        .accessibilityValue(Text(titles.joined(separator: " → ")))
        .accessibilityIdentifier("export-step-tracker")
    }
}

/// A scroll view cuts off whatever its content draws past its edge: the
/// focus ring and the shadow of a button that ends there. The content gets
/// this much room, and the scroll view grows by it, so nothing else moves.
enum ScrollEdge {
    static let room: CGFloat = 8
}

/// One export step: tracker, title, a scrolling reading area, and a
/// trailing action row that wraps onto lines of its own when it is too
/// wide (iPhone). Back stands apart at the leading edge.
struct ExportStepLayout<Content: View, Actions: View>: View {
    let tracker: ExportStepTracker
    let title: String
    /// Goes to the step before; nil on the first one.
    let onBack: (() -> Void)?
    /// Opens "Books and purchases" from a button next to the title.
    let onOpenAccount: (() -> Void)?
    let content: Content
    let actions: Actions

    init(tracker: ExportStepTracker, title: String,
         onBack: (() -> Void)? = nil, onOpenAccount: (() -> Void)? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.tracker = tracker
        self.title = title
        self.onBack = onBack
        self.onOpenAccount = onOpenAccount
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            tracker
                .padding(.bottom, 24)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onOpenAccount { AccountButton(action: onOpenAccount) }
            }
            .padding(.bottom, 24)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(ScrollEdge.room)
            }
            .padding(.horizontal, -ScrollEdge.room)
            .frame(maxHeight: .infinity)
            Divider().padding(.top, 20)
            // One layout, not ViewThatFits: ViewThatFits keeps a copy of
            // every button for its other candidate, so each keyboard
            // shortcut would be registered twice.
            HStack(alignment: .top, spacing: 12) {
                if let onBack {
                    Button(String(localized: "Back", bundle: .module), action: onBack)
                        .fixedSize()
                        .help(Text("Go to the step before", bundle: .module))
                        .accessibilityIdentifier("export-step-back")
                }
                ExportFooterLayout {
                    actions
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(.top, 16)
        }
    }
}

/// Opens "Books and purchases": the books left, and the recovery code for
/// someone who paid before. Its name shows where there is room for it.
private struct AccountButton: View {
    let action: () -> Void
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    private var name: Text { Text("Books and purchases", bundle: .module) }

    var body: some View {
        Button(action: action) {
            if isCompact {
                Image(systemName: "person.crop.circle")
                    .font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                Label { name } icon: { Image(systemName: "person.crop.circle") }
            }
        }
        .modifier(AccountButtonStyle(isCompact: isCompact))
        .fixedSize()
        .accessibilityLabel(name)
        .help(Text("See your books left or enter a recovery code", bundle: .module))
        .accessibilityIdentifier("export-account")
    }
}

private struct AccountButtonStyle: ViewModifier {
    let isCompact: Bool

    func body(content: Content) -> some View {
        if isCompact {
            content.buttonStyle(.borderless)
        } else {
            content.buttonStyle(.bordered).controlSize(.large)
        }
    }
}

/// The footer's buttons in one trailing row when they fit, otherwise one
/// per line, trailing, at full width so long labels wrap (iPhone, large
/// text). The size never grows past the row's own width: an unspecified or
/// infinite proposed width gives the row, a zero width gives the narrowest
/// stack the buttons allow.
struct ExportFooterLayout: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 8

    /// Rounding of the proposed width to whole points or pixels must not
    /// turn a row that fits into a stack.
    private static let tolerance: CGFloat = 1

    static func rowWidth(_ widths: [CGFloat], spacing: CGFloat) -> CGFloat {
        widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1))
    }

    /// The width the footer works with: the proposal, clamped to `0...row`;
    /// nil or infinite means the row.
    static func width(proposed: CGFloat?, row: CGFloat) -> CGFloat {
        guard let proposed, proposed.isFinite else { return row }
        return min(max(proposed, 0), row)
    }

    static func fitsInRow(row: CGFloat, width: CGFloat) -> Bool {
        row - width <= tolerance
    }

    /// - Parameters:
    ///   - ideal: Each button's size for an unspecified proposal.
    ///   - sizeAt: Button `index`'s size for a proposed width.
    static func size(proposedWidth: CGFloat?, ideal: [CGSize],
                     spacing: CGFloat, lineSpacing: CGFloat,
                     sizeAt: (_ index: Int, _ width: CGFloat) -> CGSize) -> CGSize {
        let row = rowWidth(ideal.map(\.width), spacing: spacing)
        let width = width(proposed: proposedWidth, row: row)
        if fitsInRow(row: row, width: width) {
            return CGSize(width: row, height: ideal.map(\.height).max() ?? 0)
        }
        let sizes = ideal.indices.map { sizeAt($0, width) }
        // A zero proposal asks for the smallest size: the widest button's
        // own minimum, still never past the row.
        let widest = sizes.map(\.width).max() ?? 0
        let heights = sizes.map(\.height)
        return CGSize(width: min(max(width, widest), row),
                      height: heights.reduce(0, +) + lineSpacing * CGFloat(max(0, heights.count - 1)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        Self.size(proposedWidth: proposal.width,
                  ideal: subviews.map { $0.sizeThatFits(.unspecified) },
                  spacing: spacing, lineSpacing: lineSpacing) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        if Self.fitsInRow(row: Self.rowWidth(ideal.map(\.width), spacing: spacing), width: bounds.width) {
            var x = bounds.maxX
            for (subview, size) in zip(subviews, ideal).reversed() {
                x -= size.width
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x -= spacing
            }
            return
        }
        var y = bounds.minY
        for subview in subviews {
            let column = ProposedViewSize(width: bounds.width, height: nil)
            let size = subview.sizeThatFits(column)
            subview.place(at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing,
                          proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            y += size.height + lineSpacing
        }
    }
}
