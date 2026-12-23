import SwiftUI

/// The triangle and bisected sun share a 100 × 50 drawing grid.
struct SolarMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 4))
        path.addLine(to: CGPoint(x: 48, y: 4))
        path.addLine(to: CGPoint(x: 24.5, y: 47))
        path.closeSubpath()
        path.addPath(SolarSun().path(in: CGRect(x: 50, y: 0, width: 46, height: 50)))
        let scale = min(rect.width / 100, rect.height / 50)
        return path.applying(CGAffineTransform(translationX: rect.midX - 49 * scale,
                                              y: rect.midY - 25 * scale).scaledBy(x: scale, y: scale))
    }
}

struct SolarSun: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for side in [-1.0, 1.0] {
            let y = 25 + 2 * side
            path.move(to: CGPoint(x: 50, y: y))
            path.addCurve(to: CGPoint(x: 96, y: y),
                          control1: CGPoint(x: 50, y: y + 30.67 * side),
                          control2: CGPoint(x: 96, y: y + 30.67 * side))
            path.closeSubpath()
        }
        let sx = rect.width / 46
        return path.applying(CGAffineTransform(translationX: rect.minX - 50 * sx, y: rect.minY)
            .scaledBy(x: sx, y: rect.height / 50))
    }
}

struct SolarLockup: View {
    var size: CGFloat = 21
    var body: some View {
        HStack(spacing: size * 0.35) {
            SolarMark().frame(width: size * 1.65, height: size * 0.83).accessibilityHidden(true)
            Text("CyphrWhispr").font(CWFont.display(size)).tracking(-size * 0.06)
        }
        .lineLimit(1).foregroundStyle(Color.cwFg1)
    }
}

struct SolarBackdrop: View {
    var body: some View {
        GeometryReader { geo in
            Image(nsImage: NSImage(named: "SolarHorizon") ?? NSImage())
                .resizable().scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .overlay(LinearGradient(colors: [.cwBg.opacity(0.66), .black.opacity(0.12)],
                                        startPoint: .leading, endPoint: .trailing))
        }
        .background(Color.cwSurface2)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct SolarRule: View {
    var body: some View { Rectangle().fill(Color.cwBorder).frame(height: 1) }
}

struct SolarPage<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionHead3(title: title, subtitle: subtitle)
                content
            }
            .padding(.horizontal, CWSpace.page).padding(.top, CWSpace.heading).padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
