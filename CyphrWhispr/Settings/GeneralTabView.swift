import SwiftUI

struct GeneralTabView: View {
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        SolarPage(title: "General", subtitle: "Choose how CyphrWhispr fits into your Mac.") {
            Card3(title: "Startup") {
                Row3(label: "Launch at login", sub: "Open CyphrWhispr when you sign in.") {
                    Toggle3(isOn: $prefs.launchAtLogin, label: "Launch at login")
                }
                Row3(label: "Show menu bar icon",
                     sub: "If hidden, reopen the app from Finder or Spotlight. Your shortcut still works.",
                     isLast: true) {
                    Toggle3(isOn: Binding(get: { !prefs.hideMenuBarIcon },
                                          set: { prefs.hideMenuBarIcon = !$0 }), label: "Show menu bar icon")
                }
            }
            Card3(title: "Setup") {
                Row3(label: "Dictation shortcut", sub: "Change how you start and stop recording.") {
                    CWButton(title: "Dictation", variant: .ghost) { SettingsView.open(.shortcut) }
                }
                Row3(label: "Permissions", sub: "Check microphone and Accessibility access.", isLast: true) {
                    CWButton(title: "Review setup", variant: .ghost) { OnboardingWindowController.shared.show() }
                }
            }
        }
    }
}
