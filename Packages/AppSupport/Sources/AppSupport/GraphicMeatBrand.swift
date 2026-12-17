import SwiftUI

/// Graphic Meat brand assets shared by every feature package (welcome screen,
/// export thank-you screen).
public enum GraphicMeatBrand {
    public static let websiteURL = URL(string: "https://graphicmeat.com")!
    public static let discordURL = URL(string: "https://discord.com/invite/3GB62ethD8")!
    public static let discussionsURL = URL(string: "https://github.com/GraphicMeat/PhotoBooks/discussions")!
    public static let reportBugURL = URL(string: "https://github.com/GraphicMeat/PhotoBooks/issues/new/choose")!
    public static let reportBugEmailURL = URL(string: "mailto:prime@graphicmeat.com?subject=PhotoBooks%20bug%20report")!
    public static let feedbackEmailURL = URL(string: "mailto:prime@graphicmeat.com?subject=PhotoBooks%20feedback")!
    public static let shareProjectEmailURL = URL(string: "mailto:prime@graphicmeat.com?subject=My%20PhotoBooks%20public%20project")!

    /// `static let` (not a computed property): as a computed property this hit
    /// the disk and decoded on the main thread on every body evaluation, which
    /// stalled the welcome screen right after a new document is created.
    public static let logo: Image = loadImage(named: "GraphicMeatLogo")

    private static func loadImage(named name: String) -> Image {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png") else {
            return Image(systemName: "globe")
        }
        #if os(macOS)
        guard let image = NSImage(contentsOf: url) else { return Image(systemName: "globe") }
        return Image(nsImage: image)
        #else
        guard let image = UIImage(contentsOfFile: url.path) else { return Image(systemName: "globe") }
        return Image(uiImage: image)
        #endif
    }
}
