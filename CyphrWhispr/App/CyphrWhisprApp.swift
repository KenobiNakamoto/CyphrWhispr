import SwiftUI
import AppKit
import UniformTypeIdentifiers  // UTType.audio / .movie filter in application(_:open:)

@main
struct CyphrWhisprApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Route the application menu and ⌘, to the same window as the
        // status item. The default Settings command would open an empty scene.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { SettingsWindowController.shared.show() }
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var coordinator = AppCoordinator()
    private var isTesting: Bool { NSClassFromString("XCTestCase") != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted unit tests must not register hotkeys, load models, or prompt TCC.
        guard !isTesting else { return }
        NSApp.setActivationPolicy(.accessory)
        // Touch the launch-at-login service so its init reconciles
        // SMAppService.mainApp.status with our prefs, and subscribes to
        // pref-change notifications for the rest of the session.
        _ = LaunchAtLoginService.shared
        _ = VelvetStore.shared
        coordinator.start()

        // First-run welcome window. Auto-opens once; closing it flips
        // `prefs.onboardingCompleted` so the next launch is quiet. Re-open
        // from About → "Show onboarding again".
        if !PreferencesStore.shared.onboardingCompleted {
            OnboardingWindowController.shared.show()
        }

        // Register the cyphr-whispr:// URL handler so `open cyphr-whispr://...`
        // can drive the app remotely (scripting, deep-links). We use the
        // legacy NSAppleEventManager API rather than `.onOpenURL` because
        // this app has no SwiftUI WindowGroup scene to attach it to.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !isTesting { coordinator.shutdown() }
    }

    /// Opening the app again while it runs (Finder, Spotlight, Launchpad,
    /// `open -a CyphrWhispr`) shows Settings. This is the way back in when
    /// the user has turned on "Hide menu bar icon" — without it the only
    /// route to Settings was the `cyphr-whispr://open-settings` URL.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        guard !isTesting else { return false }
        // The floating pill or a transcript can count as a visible window.
        // An explicit reopen should still bring Settings onto this desktop.
        SettingsWindowController.shared.show()
        return false
    }

    /// Files handed to us via Voice Memos' "Open With" submenu, Finder's
    /// Open With submenu, system Share extensions, or `open -a CyphrWhispr
    /// <file>` from the terminal — every system-level "open this with
    /// CyphrWhispr" path lands here. Registered indirectly via the
    /// `CFBundleDocumentTypes` declaration in `project.yml`, which tells
    /// macOS we're a viewer for `public.audio` / `public.movie` /
    /// `public.audiovisual-content` (always with `LSHandlerRank: Alternate`
    /// so we never displace Music.app or QuickTime as the default).
    ///
    /// Routes each URL through the same `TranscriptResultWindowController`
    /// the menu-bar drop overlay, the Transcribe-tab drop zone, and the
    /// `cyphr-whispr://transcribe-file` URL scheme already use — one result
    /// window per file, cascade-offset for legibility on multi-file bursts.
    func application(_ application: NSApplication, open urls: [URL]) {
        // LSUIElement = true means we have no Dock icon, so the result
        // window can otherwise open behind whichever app the user clicked
        // "Open With" from (Voice Memos, Finder, etc.). Explicit activate
        // puts the window in front the moment it materialises.
        NSApp.activate(ignoringOtherApps: true)
        for url in urls where Self.isMediaFile(url) {
            TranscriptResultWindowController.shared.showNewWindow(for: url)
        }
    }

    /// UTType conformance check — mirrors the predicate the menu-bar drop
    /// overlay and the Transcribe-tab drop zone use, kept here so a stray
    /// non-media file passed via `open -a CyphrWhispr foo.txt` from the
    /// terminal doesn't open a useless empty result window.
    private static func isMediaFile(_ url: URL) -> Bool {
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        else { return false }
        return type.conforms(to: .audio)
            || type.conforms(to: .movie)
            || type.conforms(to: .audiovisualContent)
    }

    /// Routes `cyphr-whispr://...` URLs to the right runtime action. Currently
    /// supports only `open-settings` but the switch is set up to grow.
    @objc func handleURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: raw) else { return }
        switch url.host {
        case "open-settings":
            SettingsWindowController.shared.show()
        case "open-onboarding":
            OnboardingWindowController.shared.show()
        case "transcribe-file":
            // `cyphr-whispr://transcribe-file?path=/Users/.../podcast.mp3`
            // — extracted via URLComponents so percent-encoding decodes
            // properly. Phase A entry point; Phase B/C/D add menu-bar,
            // Settings-tab, and Finder-Sync paths that all funnel into the
            // same `TranscriptResultWindowController.showNewWindow(for:)`.
            guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                                .queryItems?
                                .first(where: { $0.name == "path" })?
                                .value,
                  !path.isEmpty else { return }
            let fileURL = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                NSLog("[CyphrWhispr] transcribe-file URL: no file at \(fileURL.path)")
                return
            }
            TranscriptResultWindowController.shared.showNewWindow(for: fileURL)
        default:
            break
        }
    }
}
