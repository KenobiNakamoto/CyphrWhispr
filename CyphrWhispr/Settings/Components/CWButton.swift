import SwiftUI

enum CWButtonVariant {
    case primary, ghost, active, danger, foss, encrypted, downloaded, text
}

struct CWButton: View {
    let title: String
    var variant: CWButtonVariant = .primary
    var indicator: CWTokenIndicator = .none
    var live: Bool = false
    var enabled: Bool = true
    var action: () -> Void
    @State private var hovering = false

    private var prominent: Bool { variant == .primary || variant == .active }

    var body: some View {
        Button(action: action) {
            HStack(spacing: CWSpace.tight) {
                SolarIndicator(indicator: live ? .block : indicator).accessibilityHidden(true)
                Text(title)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? Color.cwBg : variant == .danger ? .cwDanger : .cwFg1)
            .padding(.horizontal, CWSpace.s3).padding(.vertical, CWSpace.s2)
            .background(prominent ? (hovering ? Color.cwAccentSecondary : .cwFg1)
                        : hovering ? .white.opacity(0.12) : variant == .text ? .clear : .cwSurface2,
                        in: RoundedRectangle(cornerRadius: CWRadius.control))
            .overlay(RoundedRectangle(cornerRadius: CWRadius.control).stroke(prominent || variant == .text ? .clear : Color.cwBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.5)
        .onHover { hovering = $0 }
    }
}
