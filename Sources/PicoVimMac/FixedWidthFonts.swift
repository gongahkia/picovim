import CoreText

/// The fixed-width font families on this Mac. Core Text answers from its
/// font database; asking AppKit opened every font file, which took seconds.
enum FixedWidthFonts {
    static func families() -> [String] {
        let traits = [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue]
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
        let collection = CTFontCollectionCreateWithFontDescriptors([wanted] as CFArray, nil)
        let found = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        // Families whose name starts with a dot are the system's own.
        return Set(found.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String })
            .filter { !$0.hasPrefix(".") }.sorted()
    }
}
