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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .trailing, spacing: 8) {
                    actions
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Large text: labels wrap instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
            }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(.top, 16)
        }
    }
}
