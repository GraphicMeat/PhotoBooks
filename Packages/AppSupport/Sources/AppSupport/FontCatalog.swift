import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// System font families for the text style bar. Families are picked by
/// display name but STORED as the family's first member's PostScript name
/// (D13) — matching the contract's `StyledText.fontName` convention;
/// "" remains "book default".
public enum FontCatalog {

    public struct Family: Identifiable, Equatable {
        public let displayName: String
        public let postScriptName: String
        public var id: String { postScriptName }

        public init(displayName: String, postScriptName: String) {
            self.displayName = displayName
            self.postScriptName = postScriptName
        }
    }

    public static func families() -> [Family] {
        #if os(macOS)
        return NSFontManager.shared.availableFontFamilies.sorted().compactMap { family in
            guard let members = NSFontManager.shared.availableMembers(ofFontFamily: family),
                  // A member is [PostScript name, style, weight (5 = regular), traits].
                  let regular = members.min(by: { distance(ofMember: $0) < distance(ofMember: $1) }),
                  let postScriptName = regular.first as? String,
                  !postScriptName.isEmpty
            else { return nil }
            return Family(displayName: family, postScriptName: postScriptName)
        }
        #else
        return UIFont.familyNames.sorted().compactMap { family in
            guard let postScriptName = UIFont.fontNames(forFamilyName: family).sorted()
                .min(by: { distance(ofFont: $0) < distance(ofFont: $1) }),
                  !postScriptName.isEmpty
            else { return nil }
            return Family(displayName: family, postScriptName: postScriptName)
        }
        #endif
    }

    // How far a face is from the family's regular, upright one. In the order
    // of their names, many families start with a bold or slanted face.
    #if os(macOS)
    private static func distance(ofMember member: [Any]) -> Int {
        let weight = member.count > 2 ? (member[2] as? Int ?? 5) : 5
        let traits = NSFontTraitMask(rawValue: member.count > 3 ? (member[3] as? UInt ?? 0) : 0)
        return abs(weight - 5) + (traits.isDisjoint(with: [.italicFontMask, .condensedFontMask, .expandedFontMask]) ? 0 : 100)
    }
    #else
    private static func distance(ofFont name: String) -> Double {
        guard let descriptor = UIFont(name: name, size: 12)?.fontDescriptor else { return .infinity }
        let traits = descriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let weight = (traits?[.weight] as? NSNumber)?.doubleValue ?? 0
        return abs(weight) + (descriptor.symbolicTraits.isDisjoint(with: [.traitItalic, .traitCondensed, .traitExpanded]) ? 0 : 100)
    }
    #endif
}
