import SwiftUI
import AppKit
import KeyboardShortcuts

/// The same live checklist is available on first launch and from Settings.
struct OnboardingView: View {
    @EnvironmentObject private var prefs: PreferencesStore
    @StateObject private var permissions = PermissionsProbe()
    @StateObject private var inventory = ModelInventory()

    /// True while a "Download recommended model" action is in flight. Set by
    /// `downloadRecommended()`; cleared when the model lands on disk or the
    /// 5-minute poll timeout fires.
    @State private var isDownloadingRecommended = false

    /// Set when the 5-minute download poll gives up, so the row can say so
    /// instead of silently falling back to the Download button.
    @State private var downloadTimedOut = false

    /// The user's real hotkey, e.g. "⌥Space". Read on each render: the
    /// Shortcut row links into Settings, and the window re-renders on the
    /// 1 Hz permission probe, so a rebind shows up within a second.
    private var hotkeyText: String {
        KeyboardShortcuts.getShortcut(for: .toggleDictation)?.description ?? "not set"
    }

    /// "hold" / "press" phrasing that matches the activation mode.
    private var dictateHowTo: String {
        switch prefs.activationMode {
        case .pushToTalk: return "Hold \(hotkeyText), speak, then release."
        case .toggle:     return "Press \(hotkeyText), speak, then press it again."
        }
    }

    /// Hardware profile is fixed per launch; capture once.
    private let profile = HardwareProfiler.profile()

    private var recommendedModel: WhisperModel {
        ModelRecommender.recommend(for: profile)
    }

    private var activeInstalled: Bool {
        inventory.rows.contains { $0.id == prefs.activeModelID && $0.isDownloaded }
    }

    private var readyToDictate: Bool {
        permissions.bothGranted && activeInstalled && KeyboardShortcuts.getShortcut(for: .toggleDictation) != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header

                Card3(title: "Setup",
                      meta: readyToDictate ? "ready" : "in progress") {
                    PermissionRows(permissions: permissions)
                    modelRow
                    hotkeyRow
                    activationRow
                }

                if readyToDictate {
                    readyBanner
                }

                Spacer(minLength: 20)
                footer
            }
            .padding(.horizontal, 28)
            .padding(.top, CWSpace.hero)
            .padding(.bottom, CWSpace.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.cwBg.ignoresSafeArea())
        .foregroundStyle(Color.cwFg1).tint(Color.cwAccent)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            inventory.refresh()
        }
        .preferredColorScheme(.dark)
        .onAppear {
            permissions.start()
            inventory.refresh()
        }
        .onDisappear { permissions.stop() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            SolarLockup(size: 28)
            Text("Your voice, in writing.").font(.system(size: 16))
        }
        .padding(CWSpace.section).frame(maxWidth: .infinity, alignment: .leading)
        .background(SolarBackdrop()).clipShape(RoundedRectangle(cornerRadius: CWRadius.lg))
        .padding(.bottom, CWSpace.section)
    }

    private var modelRow: some View {
        Row3(label: "Speech model", sub: modelSub) {
            if activeInstalled {
                CWToken(text: "Ready", variant: .downloaded, indicator: .glyph("✓"))
            } else if isDownloadingRecommended {
                CWToken(text: "Downloading", variant: .info, indicator: .block)
            } else if inventory.rows.contains(where: { $0.isDownloaded }) {
                CWButton(title: "Choose model", variant: .ghost) { SettingsView.open(.models) }
            } else {
                CWButton(title: "Download", indicator: .glyph("↓")) { downloadRecommended() }
            }
        }
    }

    private var modelSub: String {
        if activeInstalled { return prefs.activeModelName }
        if downloadTimedOut { return "The download timed out. Check your connection and try again." }
        if !isDownloadingRecommended && inventory.rows.contains(where: { $0.isDownloaded }) {
            return "Select an installed model or download \(prefs.activeModelName)."
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(recommendedModel.approxSizeMB) * 1_048_576,
                                             countStyle: .file)
        return "\(recommendedModel.displayName) · \(size)"
    }

    private var hotkeyRow: some View {
        Row3(label: "Shortcut   \(hotkeyText)",
             sub: "Change your shortcut in Dictation.") {
            CWButton(title: "Change",
                     variant: .ghost,
                     indicator: .glyph("›")) {
                openShortcutTab()
            }
        }
    }

    /// Hold-to-talk vs press-to-start, chosen up front so the first
    /// dictation behaves the way the user expects.
    private var activationRow: some View {
        Row3(label: "How to dictate",
             sub: dictateHowTo,
             isLast: true) {
            Segmented3(
                value: Binding(
                    get: { prefs.activationMode },
                    set: { prefs.activationMode = $0 }
                ),
                options: [(PreferencesStore.ActivationMode.pushToTalk, "Hold"),
                          (PreferencesStore.ActivationMode.toggle, "Toggle")]
            )
        }
    }

    // MARK: - Ready banner + footer

    private var readyBanner: some View {
        HStack(spacing: CWSpace.inset) {
            Text("✓")
                .font(CWFont.body(size: CWFont.s17, weight: .semibold))
                .foregroundColor(.cwSuccess)
            Text("You're set. \(dictateHowTo) Text appears at your cursor in any app.")
                .font(CWFont.body(size: CWFont.s13, weight: .medium))
                .foregroundColor(.cwFg1)
            Spacer()
        }
        .padding(.top, CWSpace.heading)
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: CWSpace.s3) {
            Text("Return here from Settings → General → Review setup.")
                .font(CWFont.body(size: CWFont.s11, weight: .regular))
                .foregroundColor(.cwFg3)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            CWButton(title: readyToDictate ? "Done" : "Close",
                     variant: readyToDictate ? .primary : .ghost) {
                OnboardingWindowController.shared.close()
            }
        }
        .padding(.top, 14)
    }

    // MARK: - Actions

    /// Activate the recommended model — `AppCoordinator` observes
    /// `activeModelID` and asks WhisperKit to load it, which pulls the bundle
    /// from HuggingFace on a fresh install. Poll the filesystem on a 2s
    /// cadence so the row's badge flips to "ready" the moment the file lands.
    /// Caps at 5 minutes so a stuck download doesn't leave the spinner
    /// running forever.
    private func downloadRecommended() {
        prefs.activeModelID = recommendedModel.id
        isDownloadingRecommended = true
        downloadTimedOut = false
        let targetID = recommendedModel.id
        Task {
            let deadline = Date().addingTimeInterval(300)   // 5 min
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if AppSupportPaths.isModelDownloaded(targetID) {
                    await MainActor.run {
                        inventory.refresh()
                        isDownloadingRecommended = false
                    }
                    return
                }
            }
            await MainActor.run {
                isDownloadingRecommended = false
                downloadTimedOut = true
            }
        }
    }

    private func openShortcutTab() { SettingsView.open(.shortcut) }
}

struct PermissionRows: View {
    @ObservedObject var permissions: PermissionsProbe

    var body: some View {
        microphoneRow
        accessibilityRow
    }

    private var microphoneRow: some View {
        Row3(label: "Microphone",
             sub: microphoneSub) {
            switch permissions.microphone {
            case .granted:
                CWToken(text: "Granted",
                        variant: .downloaded,
                        indicator: .glyph("✓"))
            case .notDetermined:
                CWButton(title: "Request access", variant: .primary) {
                    permissions.requestMicrophone()
                }
            case .denied:
                CWButton(title: "Open settings",
                         variant: .ghost,
                         indicator: .glyph("↗")) {
                    permissions.openMicrophoneSystemSettings()
                }
            }
        }
    }

    private var microphoneSub: String {
        switch permissions.microphone {
        case .granted:
            return "CyphrWhispr hears you only while dictation is on."
        case .notDetermined:
            return "Required to hear what you say during dictation."
        case .denied:
            return "Re-enable Microphone for CyphrWhispr in System Settings → "
                + "Privacy & Security → Microphone."
        }
    }

    private var accessibilityRow: some View {
        Row3(label: "Accessibility",
             sub: accessibilitySub) {
            switch permissions.accessibility {
            case .granted:
                CWToken(text: "Granted",
                        variant: .downloaded,
                        indicator: .glyph("✓"))
            case .missing:
                CWButton(title: "Open settings",
                         variant: .primary,
                         indicator: .glyph("↗")) {
                    permissions.openAccessibilitySystemSettings()
                }
            }
        }
    }

    private var accessibilitySub: String {
        switch permissions.accessibility {
        case .granted:
            return "Paste the transcript at your cursor."
        case .missing:
            return "Allow CyphrWhispr to paste text at your cursor."
        }
    }
}
