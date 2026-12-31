import Foundation

/// Normalized rectangle in 0–1 page space — the single coordinate system
/// shared by the layout engine, the SwiftUI renderer, and the PDF renderer.
public struct NormRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = NormRect(x: 0, y: 0, width: 1, height: 1)

    /// Right edge (`x + width`) and bottom edge (`y + height`) in the same
    /// 0–1 space. Convenience for intersection/slicing math.
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// Width/height in page-relative terms. A `NormRect`'s true on-page
    /// aspect depends on the physical page size; helpers that need true
    /// aspect must combine this with `SizeInches.aspectRatio`.
    public var aspectRatio: Double { width / height }

    /// Shrinks the rect by `amount` on every edge. Width and height clamp
    /// at zero so over-insetting never produces negative sizes.
    public func inset(by amount: Double) -> NormRect {
        NormRect(
            x: x + amount,
            y: y + amount,
            width: max(0, width - 2 * amount),
            height: max(0, height - 2 * amount)
        )
    }
}

/// Normalized point in a 0–1 coordinate space (page or image, per the consumer).
public struct NormPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Physical size in inches.
public struct SizeInches: Codable, Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public var aspectRatio: Double { width / height }
}

public extension SizeInches {
    /// Exact centimetres-per-inch conversion factor.
    static let centimetersPerInch: Double = 2.54

    /// e.g. `"7×7 in"`. Whole numbers render without a decimal; fractional
    /// sizes (8.5) render with one decimal. Matches the label that previously
    /// lived in the preset-picker views.
    var inchLabel: String {
        "\(Self.formatInches(width))×\(Self.formatInches(height)) in"
    }

    /// e.g. `"18×18 cm"`. Each dimension is rounded to the nearest whole
    /// centimetre, which reproduces the Blurb/BookWright catalog values
    /// exactly (7 in → 18 cm, 8.5 in → 22 cm, …).
    var centimeterLabel: String {
        "\(Self.centimeters(width))×\(Self.centimeters(height)) cm"
    }

    /// e.g. `"7×7 in (18×18 cm)"`.
    var dualLabel: String { "\(inchLabel) (\(centimeterLabel))" }

    private static func formatInches(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private static func centimeters(_ inches: Double) -> Int {
        Int((inches * centimetersPerInch).rounded())
    }
}

/// The units a user can type a book size in.
public enum SizeUnit: String, CaseIterable, Sendable {
    case cm, mm, inch = "in"

    private var perInch: Double {
        switch self {
        case .cm: 2.54
        case .mm: 25.4
        case .inch: 1
        }
    }

    public func inches(_ value: Double) -> Double { value / perInch }

    /// Fine enough that changing the unit and back gives the same number.
    public func value(_ inches: Double) -> Double {
        (inches * perInch * 1_000_000).rounded() / 1_000_000
    }

    /// Numbers to a tenth of a millimetre or finer, without rounding noise.
    public var fieldFormat: FloatingPointFormatStyle<Double> {
        let decimals = switch self {
        case .mm: 1
        case .cm: 2
        case .inch: 3
        }
        return .number.precision(.fractionLength(0...decimals))
    }

    /// Shortest and longest side, rounded inward so neither is refused.
    public var limits: ClosedRange<Double> {
        let steps = self == .mm ? 1.0 : 10
        let sides = PresetLibrary.customSides
        return (value(sides.lowerBound) * steps).rounded(.up) / steps ... (value(sides.upperBound) * steps).rounded(.down) / steps
    }

    /// e.g. `"23 × 27 cm"`
    public func label(_ size: SizeInches, locale: Locale = .current) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)).locale(locale)
        return "\(value(size.width).formatted(format)) × \(value(size.height).formatted(format)) \(rawValue)"
    }
}
