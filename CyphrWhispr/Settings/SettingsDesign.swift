import SwiftUI

/// Solar Flux uses a fixed palette. The Classic pill keeps its user-selected accent.
enum SettingsDesign {
    static let pageBackground = Color.cwBg
    static let sidebarWidth: CGFloat = 218
    static let menuWidth: CGFloat = 348
    static let previewHeight: CGFloat = 182
}

extension Color {
    static let cwBg = Color(hex: "#1E151F")!
    static let cwBgDeepest = Color(hex: "#190F1B")!
    static let cwBgTop = cwBg
    static let cwBgMid = cwBg
    static let cwSurface1 = Color(hex: "#281D28")!
    static let cwSurface2 = Color(hex: "#30242E")!
    static let cwSurfaceCard = cwSurface2
    static let cwFg1 = Color(hex: "#FFF0D7")!
    static let cwFg2 = Color(hex: "#DCC8C9")!
    static let cwFg3 = Color(hex: "#BEA9AE")!
    static let cwBorder = cwFg1.opacity(0.15)
    static let cwBorderStrong = cwFg1.opacity(0.27)
    static let cwBorderCard = cwBorder
    static let cwAccent = Color(hex: "#FFAB63")!
    static let cwAccentSecondary = Color(hex: "#FFC471")!

    // Curated accent presets — these are the swatches the user picks from on
    // the Customization tab. Hex values are mirrored in `AccentPreset.presets`.
    static let cwPresetViolet  = Color(red: 0.486, green: 0.302, blue: 1.000)  // #7C4DFF
    static let cwPresetMagenta = Color(red: 0.910, green: 0.298, blue: 0.788)  // #E84CC9
    static let cwPresetCrimson = Color(red: 1.000, green: 0.231, blue: 0.361)  // #FF3B5C
    static let cwPresetAmber   = Color(red: 1.000, green: 0.608, blue: 0.231)  // #FF9B3B
    static let cwPresetMint    = Color(red: 0.231, green: 0.831, blue: 0.651)  // #3BD4A6
    static let cwPresetCobalt  = Color(red: 0.231, green: 0.510, blue: 0.965)  // #3B82F6

    // Semantic aliases — read these from feature code instead of the preset
    // names so the meaning is obvious at the call site.
    static let cwSuccess = cwPresetMint
    static let cwWarning = cwPresetAmber
    static let cwDanger  = Color(hex: "#FF8274")!
    static let cwInfo    = Color(hex: "#8DD4D2")!
}

enum CWFont {
    static func display(_ size: CGFloat) -> Font {
        .custom("HelveticaNeue-Bold", size: size)
    }

    static func body(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: max(12, size + 1), weight: weight)
    }

    static func mono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom("Menlo", size: size).weight(weight)
    }

    static let s9:  CGFloat = 9
    static let s10: CGFloat = 10
    static let s11: CGFloat = 11
    static let s12: CGFloat = 12
    static let s13: CGFloat = 13
    static let s14: CGFloat = 14
    static let s17: CGFloat = 17
    static let s20: CGFloat = 20
    static let s22: CGFloat = 22
    static let s26: CGFloat = 26
}

// MARK: - Spacing / radii / motion

enum CWSpace {
    static let page: CGFloat = 34
    static let section: CGFloat = 22
    static let row: CGFloat = 15
    static let inset: CGFloat = 10
    static let fine: CGFloat = 2
    static let tight: CGFloat = 6
    static let menu: CGFloat = 13
    static let heading: CGFloat = 18
    static let hero: CGFloat = 26
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
    static let s7: CGFloat = 32
}

enum CWRadius {
    static let xs:   CGFloat = 4
    static let compact: CGFloat = 6
    static let sm:   CGFloat = 7
    static let control: CGFloat = 8
    static let segment: CGFloat = 9
    static let banner: CGFloat = 13
    static let md:   CGFloat = 10
    static let lg:   CGFloat = 12
    static let xl:   CGFloat = 14       // window
    static let pill: CGFloat = 999
}

extension Animation {
    /// Snappy motion for hover / press feedback — under 150ms so taps feel direct.
    static var cwFast: Animation { .timingCurve(0.16, 0.84, 0.30, 1.0, duration: 0.120) }
    /// Standard motion for tab transitions, sheet swaps, sidebar selection.
    static var cwMain: Animation { .timingCurve(0.16, 0.84, 0.30, 1.0, duration: 0.220) }
}
