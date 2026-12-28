import SwiftUI

/// The native menu also powers the alternate click and keyboard commands.
struct SolarMenu: View {
    let menu: NSMenu
    let close: () -> Void
    @State private var hovered: Int?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SolarLockup(size: 20)
                Spacer()
                Text("CW / 01").font(CWFont.mono(size: 10)).tracking(1)
                    .padding(.horizontal, 7).padding(.vertical, CWSpace.s1)
                    .background(Color.cwBg.opacity(0.65), in: Capsule())
            }
            .padding(.horizontal, CWSpace.s5).frame(height: 58)
            .background(SolarBackdrop())
            VStack(spacing: 0) {
                ForEach(Array(menu.items.enumerated()), id: \.element) { index, item in
                    if item.isSeparatorItem {
                        SolarRule().padding(.vertical, 3)
                    } else if let submenu = item.submenu {
                        SolarSubmenu(menu: submenu, close: close) {
                            row(item, index: index)
                        }
                        .onHover { hovered = $0 ? index : nil }
                    } else if let key = item.keyEquivalent.first {
                        action(item, index: index).keyboardShortcut(KeyEquivalent(key), modifiers: .command)
                    } else {
                        action(item, index: index)
                    }
                }
            }
            .padding(.horizontal, CWSpace.s2).padding(.vertical, 7)
        }
        .frame(width: SettingsDesign.menuWidth)
        .foregroundStyle(Color.cwFg1)
        .background(Color.cwBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
    }

    private func perform(_ item: NSMenuItem, in menu: NSMenu) {
        let index = menu.index(of: item)
        guard index >= 0, item.isEnabled else { return }
        close()
        menu.performActionForItem(at: index)
    }

    private func action(_ item: NSMenuItem, index: Int) -> some View {
        Button { perform(item, in: menu) } label: { row(item, index: index) }
            .buttonStyle(.plain)
            .onHover { hovered = $0 ? index : nil }
            .disabled(!item.isEnabled)
    }

    private func row(_ item: NSMenuItem, index: Int) -> some View {
        HStack(spacing: CWSpace.s2) {
            if index == 0 { Circle().fill(Color.cwAccent).frame(width: 7, height: 7) }
            Text(item.title).font(.system(size: 14, weight: index == 0 ? .semibold : .regular))
                .foregroundColor(index == 0 ? .cwAccent : .cwFg1).fixedSize()
            Spacer()
            if let value = item.representedObject as? String {
                Text(value).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            } else if !item.keyEquivalent.isEmpty {
                Text("⌘ " + item.keyEquivalent.uppercased()).font(.system(size: 12))
            }
            if item.submenu != nil {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
            }
        }
        .foregroundColor(.cwFg2)
        .padding(.horizontal, CWSpace.menu).frame(height: 34)
        .background(hovered == index && item.isEnabled ? Color.cwSurface2 : .clear,
                    in: RoundedRectangle(cornerRadius: CWRadius.sm))
        .opacity(item.isEnabled ? 1 : 0.55)
        .contentShape(Rectangle())
    }
}

/// Use the actual NSMenu for long language lists, type-to-select and checkmarks.
/// A transparent background view supplies an anchor even for keyboard activation.
private struct SolarSubmenu<Content: View>: View {
    let menu: NSMenu
    let close: () -> Void
    @ViewBuilder var content: Content
    @State private var anchor = NSView()

    var body: some View {
        Button {
            let at = NSPoint(x: anchor.bounds.maxX - 10, y: anchor.bounds.maxY)
            if menu.popUp(positioning: nil, at: at, in: anchor) { close() }
        } label: {
            content
        }
        .buttonStyle(.plain)
        .background(Anchor(view: anchor).allowsHitTesting(false))
        .accessibilityHint("Opens a menu")
    }

    private struct Anchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}
