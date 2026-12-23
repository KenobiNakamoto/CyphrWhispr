import SwiftUI
import AppKit

/// Settings → About. v2 glass redesign — centred hero (app icon + name +
/// version + tagline) over a soft accent wash, three info rows (source /
/// license / privacy), then a "Diagnostics" card with three read-only
/// rows.
///
/// The accent picker that used to live here has moved to the Customization
/// tab — accent state still lives on `PreferencesStore` so the move is
/// purely cosmetic.
struct AboutTabView: View {
    @EnvironmentObject private var prefs: PreferencesStore
    /// Same 1 Hz probe onboarding uses, so Diagnostics shows live
    /// permission state instead of fixed text.
    @StateObject private var permissions = PermissionsProbe()

    /// Catalog name of the active model; custom imports show their ID.
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    var body: some View {
        SolarPage(title: "About") {
            HStack(spacing: CWSpace.s4) {
                Image(nsImage: NSImage(named: "AppIcon") ?? NSApp.applicationIconImage ?? NSImage())
                    .resizable().frame(width: 92, height: 92).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: CWSpace.tight) {
                    Text("CyphrWhispr").font(CWFont.display(30)).tracking(-1.5)
                    Text("Your voice, in writing.").font(.system(size: 15))
                    Text("V\(version)   /   BUILD \(build)   ·   SOLAR FLUX")
                        .font(CWFont.mono(size: 11)).padding(.top, CWSpace.s1)
                }
            }
            .padding(CWSpace.section).frame(maxWidth: .infinity, alignment: .leading)
            .background(SolarBackdrop()).clipShape(RoundedRectangle(cornerRadius: CWRadius.lg))
            .padding(.bottom, CWSpace.s6)
            Card3(title: "On this Mac") {
                PermissionRows(permissions: permissions)
                Row3(label: "Speech model", sub: "Audio is transcribed on this Mac.", isLast: true) {
                    Text(prefs.activeModelName).foregroundColor(.cwFg2)
                }
            }
            Card3(title: "Resources") {
                Row3(label: "Welcome", sub: "Check your shortcut, activation and permissions.") {
                    CWButton(title: "Review setup", variant: .ghost) { OnboardingWindowController.shared.show() }
                }
                Row3(label: "Source code", sub: "MIT License", isLast: true) {
                    CWButton(title: "View on GitHub", variant: .ghost, indicator: .glyph("↗")) {
                        if let url = URL(string: "https://github.com/KenobiNakamoto/CyphrWhispr") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
        .onAppear { permissions.start() }
        .onDisappear { permissions.stop() }
    }
}
