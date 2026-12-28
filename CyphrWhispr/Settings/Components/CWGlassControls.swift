import SwiftUI
import AppKit

struct SectionHead3: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(CWFont.display(34)).tracking(-1.6)
                .foregroundColor(.cwFg1).accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.system(size: 15)).foregroundColor(.cwFg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, CWSpace.section)
    }
}

struct Card3<Content: View, HeaderTrailing: View>: View {
    var title: String? = nil
    var meta: String?  = nil
    let content: Content
    let headerTrailing: HeaderTrailing

    /// Primary initialiser — used when the card needs a custom trailing
    /// accessory in its title bar (e.g. the "[ EDIT ]" toggle on the
    /// Models → Installed card). The `meta` text still renders to the
    /// left of the accessory, so the caller can show BOTH "5 VARIANTS"
    /// and the button without rebuilding the header from scratch.
    init(title: String? = nil,
         meta: String? = nil,
         @ViewBuilder content: () -> Content,
         @ViewBuilder headerTrailing: () -> HeaderTrailing) {
        self.title = title
        self.meta = meta
        self.content = content()
        self.headerTrailing = headerTrailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: CWSpace.inset) {
                    Text(title.uppercased()).tracking(1.2).foregroundColor(.cwAccent)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let meta { Text(meta).foregroundColor(.cwFg3) }
                    headerTrailing
                }
                .font(CWFont.mono(size: 11)).padding(.bottom, CWSpace.inset)
                SolarRule()
            }
            content
            SolarRule()
        }
        .padding(.bottom, CWSpace.s6)
    }
}

extension Card3 where HeaderTrailing == EmptyView {
    init(title: String? = nil,
         meta: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.init(title: title,
                  meta: meta,
                  content: content,
                  headerTrailing: { EmptyView() })
    }
}

struct Row3<Control: View>: View {
    let label: String
    var sub: String? = nil
    var isLast: Bool = false
    @ViewBuilder var control: Control

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: CWSpace.s5) {
                VStack(alignment: .leading, spacing: CWSpace.s1) {
                    Text(label).font(.system(size: 16, weight: .semibold)).foregroundColor(.cwFg1)
                    if let sub {
                        Text(sub).font(.system(size: 13)).foregroundColor(.cwFg2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                control.layoutPriority(1)
            }
            .padding(.vertical, CWSpace.row)
            if !isLast { SolarRule() }
        }
    }
}

struct Toggle3: View {
    @Binding var isOn: Bool
    var label: String
    var body: some View {
        Toggle(label, isOn: $isOn).toggleStyle(.switch).labelsHidden().tint(Color.cwAccent)
    }
}

struct Segmented3<T: Hashable>: View {
    @Binding var value: T
    let options: [(value: T, label: String)]
    @State private var hovered: T?

    var body: some View {
        HStack(spacing: CWSpace.fine) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == value
                Button { value = option.value } label: {
                    Text(option.label)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, CWSpace.s3).frame(height: 29)
                        .foregroundColor(selected ? .cwBg : .cwFg1)
                        .background(selected ? Color.cwFg1 : hovered == option.value ? .white.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: CWRadius.compact))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? option.value : nil }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3).fixedSize()
        .background(Color.cwSurface2, in: RoundedRectangle(cornerRadius: CWRadius.segment))
        .overlay(RoundedRectangle(cornerRadius: CWRadius.segment).stroke(Color.cwBorder))
    }
}

struct AccentPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let color: Color
    let hex: String

    static let presets: [AccentPreset] = [
        .init(id: "violet",  name: "Violet",  color: .cwPresetViolet,  hex: "#7C4DFF"),
        .init(id: "magenta", name: "Magenta", color: .cwPresetMagenta, hex: "#E84CC9"),
        .init(id: "crimson", name: "Crimson", color: .cwPresetCrimson, hex: "#FF3B5C"),
        .init(id: "amber",   name: "Amber",   color: .cwPresetAmber,   hex: "#FF9B3B"),
        .init(id: "mint",    name: "Mint",    color: .cwPresetMint,    hex: "#3BD4A6"),
        .init(id: "cobalt",  name: "Cobalt",  color: .cwPresetCobalt,  hex: "#3B82F6"),
    ]
}

// MARK: - Swatch picker
//
// One circular preset chip in the accent grid. Selection state shows a
// white ring + outer glow in the preset's own colour.

struct Swatch3: View {
    let preset: AccentPreset
    @Binding var accentHex: String

    private var selected: Bool {
        accentHex.caseInsensitiveCompare(preset.hex) == .orderedSame
    }

    var body: some View {
        Button { accentHex = preset.hex } label: {
            Circle()
                .fill(preset.color)
                .frame(width: 26, height: 26)
                .overlay(
                    Circle().stroke(Color.white.opacity(0.25), lineWidth: 1)
                        .blendMode(.plusLighter)
                )
                .padding(CWSpace.s1)
                .overlay(
                    Circle().stroke(selected ? Color.white : .clear, lineWidth: 1.5)
                )
                .background(
                    Circle().stroke(selected ? preset.color : .clear, lineWidth: 1)
                        .padding(CWSpace.fine)
                )
                .shadow(color: selected ? preset.color.opacity(0.55) : .clear, radius: 10)
        }
        .buttonStyle(.plain)
        .help(preset.name)
    }
}

// MARK: - Custom hex picker

#if os(macOS)
/// Embeds a borderless `NSColorWell` so users get the full macOS colour
/// panel (drag-droppable, eyedropper, sliders). On change, the picked
/// colour is round-tripped to sRGB and written back as a `#RRGGBB` hex
/// string into `PreferencesStore.accentHex`.
struct HexPicker3: View {
    @Binding var hex: String

    var body: some View {
        HStack(spacing: CWSpace.inset) {
            ColorWell(hex: $hex)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: CWRadius.compact))
                .overlay(RoundedRectangle(cornerRadius: CWRadius.compact).stroke(Color.white.opacity(0.20), lineWidth: 1))

            Text(hex.uppercased())
                .font(CWFont.mono(size: CWFont.s12, weight: .medium))
                .tracking(0.6)
                .foregroundColor(.cwFg1)
        }
        .padding(.leading, CWSpace.s1).padding(.trailing, CWSpace.inset)
        .padding(.vertical, CWSpace.s1)
        .background(
            RoundedRectangle(cornerRadius: CWRadius.control)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(0.04), Color.white.opacity(0.02)],
                    startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: CWRadius.control).stroke(Color.cwBorder, lineWidth: 1))
    }
}

private struct ColorWell: NSViewRepresentable {
    @Binding var hex: String

    func makeCoordinator() -> Coordinator { Coordinator(hex: $hex) }

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell()
        well.isBordered = false
        well.color = NSColor(Color(hex: hex) ?? .cwAccent)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        return well
    }

    func updateNSView(_ nsView: NSColorWell, context: Context) {
        nsView.color = NSColor(Color(hex: hex) ?? .cwAccent)
    }

    final class Coordinator: NSObject {
        var hex: Binding<String>
        init(hex: Binding<String>) { self.hex = hex }
        @objc func changed(_ well: NSColorWell) {
            guard let rgb = well.color.usingColorSpace(.sRGB) else { return }
            let r = Int((rgb.redComponent   * 255).rounded())
            let g = Int((rgb.greenComponent * 255).rounded())
            let b = Int((rgb.blueComponent  * 255).rounded())
            hex.wrappedValue = String(format: "#%02X%02X%02X", r, g, b)
        }
    }
}
#endif
