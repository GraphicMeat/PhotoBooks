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

/// One export step: tracker, title, a scrolling reading area, and a
/// trailing action row that wraps onto lines of its own when it is too
/// wide (iPhone).
struct ExportStepLayout<Content: View, Actions: View>: View {
    let tracker: ExportStepTracker
    let title: String
    let content: Content
    let actions: Actions

    init(tracker: ExportStepTracker, title: String,
         @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.tracker = tracker
        self.title = title
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            tracker
                .padding(.bottom, 24)
            Text(title)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 24)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            Divider().padding(.top, 20)
            // One layout, not ViewThatFits: ViewThatFits keeps a copy of
            // every button for its other candidate, so each keyboard
            // shortcut would be registered twice.
            ExportFooterLayout {
                actions
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(.top, 16)
        }
    }
}

/// The footer's buttons in one trailing row when they fit, otherwise one
/// per line, trailing, at full width so long labels wrap (iPhone, large
/// text).
struct ExportFooterLayout: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 8

    private func rowWidth(_ subviews: Subviews) -> CGFloat {
        subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +)
            + spacing * CGFloat(max(0, subviews.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = rowWidth(subviews)
        let width = proposal.width ?? row
        if row <= width {
            let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
            return CGSize(width: width, height: height)
        }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + lineSpacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if rowWidth(subviews) <= bounds.width {
            var x = bounds.maxX
            for subview in subviews.reversed() {
                let size = subview.sizeThatFits(.unspecified)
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
