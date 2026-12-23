import Foundation
import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Default = ⌥Space (Option + Space). Easy to hold one-handed, not used by
    /// any built-in macOS app shortcut. The text-input mapping for ⌥Space (a
    /// non-breaking space character) doesn't interfere because we register a
    /// global hotkey via Carbon's RegisterEventHotKey, which runs before the
    /// active app sees the keystroke. The user can rebind it from Settings →
    /// Shortcut at any time.
    static let toggleDictation = Self(
        "toggleDictation",
        default: .init(.space, modifiers: [.option])
    )
}

/// Bridges the global hotkey to `AppCoordinator`. Two responsibilities:
///
///   1. **Activation mode.** In `pushToTalk` mode, key-down triggers
///      `onPress` and key-up triggers `onRelease` — the user holds the
///      chord for the duration of the dictation. In `toggle` mode, a
///      key-down starts a session when none is running and stops the
///      running one otherwise (the up event is ignored). The mode is read
///      at event time, so a mode flip in Settings or the menu takes effect
///      on the very next press.
///
///   2. **Inhibit-while-typing.** When one of CyphrWhispr's own windows
///      has a text field focused (History search, Polish prompt), suppress
///      the press callback so ⌥Space typed there doesn't start dictation.
///      Other apps are never affected — see `shouldInhibit()`. Opt-out
///      per-user via `prefs.inhibitWhileTyping = false`.
@MainActor
final class HotkeyManager {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    /// Asked on every toggle-mode key-down: is a dictation session running
    /// right now? The coordinator owns session state. A local "armed" flag
    /// used to live here and drifted out of sync whenever the coordinator
    /// rejected a press (e.g. during the 2 s error window) — the next press
    /// then became a no-op "stop" and the user had to press again.
    var isSessionActive: (() -> Bool)?

    /// Observer token for the activation-mode change notification. Stored
    /// so we can remove it on deinit (avoids a leaked observer if the
    /// manager is ever recreated).
    private var activationModeObserver: NSObjectProtocol?

    /// KeyboardShortcuts 2.x *appends* `onKeyDown` / `onKeyUp` handlers —
    /// it never replaces them. Registering again on each mode change used
    /// to leave the push-to-talk key-up handler alive after switching to
    /// toggle mode, so releasing the key stopped dictation at once. We now
    /// register exactly once and branch on the mode inside the handler.
    private var isInstalled = false

    init() {
        // This is a Settings / menu event, not a hotkey event, so it fires
        // from the main thread.
        activationModeObserver = NotificationCenter.default.addObserver(
            forName: .activationModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.activationModeDidChange()
            }
        }
    }

    deinit {
        if let token = activationModeObserver {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Registers the key-down / key-up handlers. Idempotent.
    func install() {
        guard !isInstalled else { return }
        isInstalled = true
        KeyboardShortcuts.onKeyDown(for: .toggleDictation) { [weak self] in
            self?.handleKeyDown()
        }
        KeyboardShortcuts.onKeyUp(for: .toggleDictation) { [weak self] in
            self?.handleKeyUp()
        }
    }

    /// A session started under the old mode would wait for a key event the
    /// new mode never sends (e.g. a key-up in toggle mode). Finish it now so
    /// the user isn't left with a pill that won't stop.
    private func activationModeDidChange() {
        if isSessionActive?() == true {
            onRelease?()
        }
    }

    private func handleKeyDown() {
        switch PreferencesStore.shared.activationMode {
        case .pushToTalk:
            if shouldInhibit() { return }
            onPress?()
        case .toggle:
            if isSessionActive?() == true {
                // Stopping is never inhibited — the user has an active
                // dictation and must be able to end it from any field.
                onRelease?()
            } else {
                if shouldInhibit() { return }
                onPress?()
            }
        }
    }

    private func handleKeyUp() {
        // Inhibit-while-typing only suppresses the START of a session.
        // Once a session has begun, the release should still finalise it.
        guard PreferencesStore.shared.activationMode == .pushToTalk else { return }
        onRelease?()
    }

    /// Returns true when the user has the pref enabled AND one of
    /// CyphrWhispr's own windows is key with a text-input responder focused.
    ///
    /// Deliberately scoped to our own UI: `NSApp.keyWindow` is nil whenever
    /// another app is frontmost, so dictating into other apps is never
    /// blocked. Blocking it system-wide would defeat the app's purpose —
    /// dictating into a focused text field IS the main use case.
    private func shouldInhibit() -> Bool {
        let prefs = PreferencesStore.shared
        guard prefs.inhibitWhileTyping else { return false }
        guard let key = NSApp.keyWindow else { return false }
        if let responder = key.firstResponder,
           responder.conforms(to: NSTextInputClient.self) {
            return true
        }
        return false
    }
}
