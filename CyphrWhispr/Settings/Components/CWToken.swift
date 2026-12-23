import SwiftUI

enum CWTokenVariant {
    case active, custom, downloaded, recommended, missing, local, encrypted, foss, info, meta

    var staticColor: Color {
        switch self {
        case .active, .recommended: return .cwAccent
        case .downloaded, .local: return .cwSuccess
        case .missing: return .cwDanger
        case .encrypted, .info: return .cwInfo
        default: return .cwFg2
        }
    }
}

enum CWTokenIndicator {
    case block, hollow, glyph(String), none
}

enum CWTokenSize { case sm, md, lg }

struct SolarIndicator: View {
    let indicator: CWTokenIndicator
    var body: some View {
        switch indicator {
        case .block: Circle().frame(width: 6, height: 6)
        case .hollow: Circle().stroke(lineWidth: 1.5).frame(width: 7, height: 7)
        case .glyph(let glyph): Text(glyph)
        case .none: EmptyView()
        }
    }
}

struct CWToken: View {
    let text: String
    var variant: CWTokenVariant = .info
    var indicator: CWTokenIndicator = .none
    var live: Bool = false
    var size: CWTokenSize = .md

    var body: some View {
        HStack(spacing: CWSpace.tight) {
            SolarIndicator(indicator: live ? .block : indicator).accessibilityHidden(true)
            Text(text)
        }
        .font(.system(size: size == .sm ? 11 : size == .lg ? 14 : 13, weight: .medium))
        .foregroundColor(variant.staticColor)
    }
}
