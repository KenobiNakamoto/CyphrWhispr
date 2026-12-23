import SwiftUI

struct SettingsView: View {
    // Keep existing defaults and deep links valid across the navigation change.
    enum Tab: String, CaseIterable, Identifiable {
        case shortcut = "Shortcut"
        case customization = "Customization"
        case models = "Models"
        case polish = "Polish"
        case transcribe = "Transcribe"
        case history = "History"
        case general = "General"
        case about = "About"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .shortcut: return "Dictation"
            case .customization: return "Pill"
            case .polish: return "Text cleanup"
            case .transcribe: return "Files"
            default: return rawValue
            }
        }
    }

    @AppStorage("cw.settings.tab") private var selectedRaw = Tab.shortcut.rawValue
    @State private var hovered: Tab?
    private var selected: Tab { Tab(rawValue: selectedRaw) ?? .shortcut }

    static func open(_ tab: Tab) {
        UserDefaults.standard.set(tab.rawValue, forKey: "cw.settings.tab")
        SettingsWindowController.shared.show()
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                SolarLockup().padding(.leading, 9).padding(.vertical, CWSpace.section)
                ForEach(Array(Tab.allCases.enumerated()), id: \.element) { index, tab in
                    if let section = [Tab.shortcut: "VOICE", .transcribe: "LIBRARY", .general: "APP"][tab] {
                        Text(section).font(CWFont.mono(size: 11)).tracking(1.4)
                            .foregroundStyle(Color.cwFg2).padding(.leading, 14)
                            .padding(.top, 14).padding(.bottom, 5)
                    }
                    let active = tab == selected
                    Button { selectedRaw = tab.rawValue } label: {
                        HStack(spacing: CWSpace.s3) {
                            Text(String(format: "%02d", index + 1))
                                .font(CWFont.mono(size: 10)).accessibilityHidden(true)
                            Text(tab.title).font(.system(size: 15, weight: active ? .semibold : .regular))
                            Spacer()
                        }
                        .padding(.horizontal, 14).frame(height: 37)
                        .foregroundStyle(active ? Color.cwAccent : .cwFg1)
                        .background(active ? Color.cwBg : hovered == tab ? .white.opacity(0.06) : .clear,
                                    in: RoundedRectangle(cornerRadius: CWRadius.control))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .onHover { hovered = $0 ? tab : nil }
                }
                Spacer(minLength: 10)
                SolarRule()
                HStack {
                    SolarMark().frame(width: 32, height: 16).accessibilityHidden(true)
                    Spacer()
                    Text("ON DEVICE").font(CWFont.mono(size: 11)).tracking(1.1)
                }
                .padding(.horizontal, CWSpace.inset).frame(height: 47)
            }
            .padding(.horizontal, CWSpace.s3).frame(width: SettingsDesign.sidebarWidth)
            .background(Color.cwSurface2.ignoresSafeArea())
            Rectangle().fill(Color.cwBorder).frame(width: 1).ignoresSafeArea()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Color.cwFg1)
        .tint(Color.cwAccent)
        .background(Color.cwBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .frame(minWidth: 880, idealWidth: 960, maxWidth: .infinity,
               minHeight: 570, idealHeight: 690, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
        Group {
            switch selected {
            case .general:       GeneralTabView()
            case .shortcut:      ShortcutTabView()
            case .models:        ModelsTabView()
            case .transcribe:    TranscribeTabView()
            case .polish:        PolishTabView()
            case .history:       HistoryTabView()
            case .customization: CustomizationTabView()
            case .about:         AboutTabView()
            }
        }
        .transition(.opacity)
        .id(selected)
    }
}
