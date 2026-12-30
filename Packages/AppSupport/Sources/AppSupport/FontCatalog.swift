import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// System font families for the text style bar. Families are picked by
/// display name but STORED as the PostScript name of its regular font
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
            let names = UIFont.fontNames(forFamilyName: family).sorted()
            // Asked for a family alone, the system answers with its regular font.
            let regular = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: 12).fontName
            guard let postScriptName = names.contains(regular) ? regular : names.first, !postScriptName.isEmpty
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
    #endif

    /// The families for a font menu. A chosen font that is not its family's
    /// entry gets its own, so the menu is never blank.
    public static func families(including fontName: String) -> [Family] {
        let all = families()
        guard !fontName.isEmpty, !all.contains(where: { $0.postScriptName == fontName }) else { return all }
        return all + [Family(displayName: fontName, postScriptName: fontName)]
    }
}
