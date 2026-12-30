import Foundation

/// Templates target an aspect class, not an exact trim size. Preset switches
/// within the same class are instant (normalized coords just rescale);
/// cross-class switches trigger relayout.
public enum AspectClass: String, Codable, Sendable {
    case square, landscape, portrait
}

/// A print service page format. Data-driven: new services/sizes are new
/// entries in presets.json, no code changes.
public struct PrintPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: String                  // e.g. "blurb-small-square"
    public var displayName: String
    public var trimSize: SizeInches
    public var bleed: Double               // inches, each edge
    public var safeMargin: Double          // inches, from trim
    public var minPages: Int
    public var maxPages: Int
    public var spineBase: Double           // spine inches = spineBase + spinePerPage * pageCount
    public var spinePerPage: Double

    public init(
        id: String,
        displayName: String,
        trimSize: SizeInches,
        bleed: Double,
        safeMargin: Double,
        minPages: Int,
        maxPages: Int,
        spineBase: Double,
        spinePerPage: Double
    ) {
        self.id = id
        self.displayName = displayName
        self.trimSize = trimSize
        self.bleed = bleed
        self.safeMargin = safeMargin
        self.minPages = minPages
        self.maxPages = maxPages
        self.spineBase = spineBase
        self.spinePerPage = spinePerPage
    }

    /// Derived from trim size — computed, never encoded. Square wins inside
    /// a 5% tolerance band (matches the engine's orientation tolerance).
    public var aspectClass: AspectClass {
        let aspect = trimSize.aspectRatio
        if abs(aspect - 1) < 0.05 { return .square }
        return aspect > 1 ? .landscape : .portrait
    }
}

/// Loads the bundled presets.json. A missing or invalid bundled resource is
/// a build defect, not a runtime condition — hence `fatalError`, not `throws`
/// (the contract pins `all()` and `preset(id:)` as non-throwing).
public enum PresetLibrary {

    private struct PresetsFile: Decodable {
        var comment: String
        var presets: [PrintPreset]
    }

    private static let presets: [PrintPreset] = {
        guard let url = Bundle.module.url(forResource: "presets", withExtension: "json") else {
            fatalError("PhotoBookCore: presets.json missing from bundle resources")
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(PresetsFile.self, from: data).presets
        } catch {
            fatalError("PhotoBookCore: presets.json is invalid: \(error)")
        }
    }()

    public static func all() -> [PrintPreset] {
        presets
    }

    public static func preset(id: String) -> PrintPreset? {
        // On the list in test builds before 1.4.2; those books must still open.
        let id = id == "generic-portrait-23x27" ? "\(customPrefix)9.0551x10.6299" : id
        return presets.first { $0.id == id } ?? customPreset(id: id)
    }

    // MARK: Sizes typed by the user

    static let customPrefix = "custom-"

    /// Shortest and longest page side a custom size may have, in inches.
    public static let customSides = 4.0...20.0

    /// The format for a size the user typed, with the bleed, spine and page
    /// limits of a plain print book. A size on the list gives that one; nil
    /// when a side is too short or too long.
    public static func custom(_ size: SizeInches) -> PrintPreset? {
        presets.first { abs($0.trimSize.width - size.width) < 0.02 && abs($0.trimSize.height - size.height) < 0.02 }
            ?? customPreset(id: "\(customPrefix)\(rounded(size.width))x\(rounded(size.height))")
    }

    /// The id carries the size, so a saved book needs nothing else.
    private static func customPreset(id: String) -> PrintPreset? {
        guard id.hasPrefix(customPrefix), var preset = presets.first(where: { $0.id == "generic-a4-portrait" }) else { return nil }
        let sides = id.dropFirst(customPrefix.count).split(separator: "x").compactMap { Double($0) }
        guard sides.count == 2, sides.allSatisfy(customSides.contains) else { return nil }
        preset.id = id
        preset.trimSize = SizeInches(width: sides[0], height: sides[1])
        let cm = sides.map { side -> String in
            let tenths = Int((side * 25.4).rounded())
            return tenths.isMultiple(of: 10) ? "\(tenths / 10)" : "\(Double(tenths) / 10)"
        }
        preset.displayName = "\(cm[0]) × \(cm[1]) cm"
        return preset
    }

    private static func rounded(_ inches: Double) -> Double { (inches * 10_000).rounded() / 10_000 }
}

extension PrintPreset {
    /// True for a size the user typed instead of picking one.
    public var isCustom: Bool { id.hasPrefix(PresetLibrary.customPrefix) }
}

extension Book {
    /// True when the user typed the book's size instead of picking one.
    public var isCustomSize: Bool { PresetLibrary.preset(id: presetID)?.isCustom == true }
}
