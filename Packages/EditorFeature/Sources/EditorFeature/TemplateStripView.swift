import EditCore
import ModelLayer
import PhotoBookCore
import PhotoBookRender
import SwiftUI

/// Layout options for the selected page, grouped by photo count (high → low).
/// Each group shows that count's candidate wireframes; tapping one re-lays the
/// page at that count (reflowing the downstream run as needed).
struct TemplateStripView: View {
    let groups: [(count: Int, candidates: [LayoutCandidate])]
    let textLayouts: [LayoutCandidate]
    /// Text layouts stay in view, or the page would jump when a text is locked.
    let isTextLocked: Bool
    let pageAspect: Double
    let onApply: @MainActor (Int, LayoutCandidate) -> Void
    let onApplyText: @MainActor (LayoutCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(String(localized: "Layouts for this page", bundle: .module), systemImage: "rectangle.3.group")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                if !textLayouts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        (isTextLocked ? Text("Unlock the text to change the layout", bundle: .module) : Text("With text", bundle: .module))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            ForEach(Array(textLayouts.enumerated()), id: \.offset) { index, candidate in
                                Button {
                                    onApplyText(candidate)
                                } label: {
                                    LayoutWireframeView(candidate: candidate)
                                        .aspectRatio(pageAspect, contentMode: .fit)
                                        .frame(height: 60)
                                }
                                .buttonStyle(.plain)
                                .help(Text("Use text layout \(index + 1)", bundle: .module))
                                .accessibilityLabel(Text("Use text layout \(index + 1)", bundle: .module))
                                .accessibilityIdentifier("template-strip-text-\(index)")
                            }
                        }
                        .disabled(isTextLocked)
                        .opacity(isTextLocked ? 0.4 : 1)
                    }
                }
                ForEach(groups, id: \.count) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(group.count) photos", bundle: .module)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            ForEach(Array(group.candidates.enumerated()), id: \.offset) { index, candidate in
                                Button {
                                    onApply(group.count, candidate)
                                } label: {
                                    LayoutWireframeView(candidate: candidate)
                                        .aspectRatio(pageAspect, contentMode: .fit)
                                        .frame(height: 60)
                                }
                                .buttonStyle(.plain)
                                .help(Text("Use \(group.count)-photo layout \(index + 1)", bundle: .module))
                                .accessibilityIdentifier("template-strip-\(group.count)-\(index)")
                            }
                        }
                    }
                }
            }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(.thinMaterial)
        .accessibilityIdentifier("template-strip")
    }
}

/// Spread template options for the selected spread (Task B5). Unlike
/// `TemplateStripView`, v1 offers only templates matching the spread's
/// CURRENT photo count, so there is no per-count grouping — a single flat
/// row of wireframes at 2× page aspect (the double-wide spread canvas).
struct SpreadTemplateStripView: View {
    let templates: [SpreadTemplateProvider.Template]
    let pageAspect: Double
    let onApply: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(String(localized: "Layouts for this spread", bundle: .module), systemImage: "rectangle.split.2x1")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                ForEach(Array(templates.enumerated()), id: \.element.id) { index, template in
                    Button {
                        onApply(template.id)
                    } label: {
                        LayoutWireframeView(photoFrames: template.photoFrames,
                                            textFrames: template.textFrames)
                            .aspectRatio(pageAspect * 2, contentMode: .fit)
                            .frame(height: 60)
                    }
                    .buttonStyle(.plain)
                    .help(Text("Use spread layout \(index + 1)", bundle: .module))
                    .accessibilityIdentifier("spread-template-strip-\(template.id)")
                }
            }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(.thinMaterial)
        .accessibilityIdentifier("spread-template-strip")
    }
}
