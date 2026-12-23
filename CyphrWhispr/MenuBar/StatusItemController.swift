import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KeyboardShortcuts  // .toggleDictation name + getShortcut for menu header

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    var onCancelDictation: (() -> Void)?
    @objc private func cancelDictationTapped() { onCancelDictation?() }

    var onQuit: (() -> Void)?

    /// Fires when the user picks "Transcribe File…" from the menu, or drops
    /// a media file directly onto the status item glyph.
    ///
    /// - `nil`  → the user picked the menu item, so the host should present
    ///            an `NSOpenPanel` filtered to audio/video.
    /// - `URL`  → a media file the user dragged onto the icon; pass it
    ///            straight to `TranscriptResultWindowController.showNewWindow(for:)`.
    var onTranscribeFile: ((URL?) -> Void)?

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var panel: NSHostingController<SolarMenu>?
    private var hideObserver: NSObjectProtocol?

    /// Cached "last app state" so we can re-apply it after the menu-bar
    /// icon is hidden and then shown again. Without this, re-installing
    /// would put us back to `.idle` even if the user was mid-dictation
    /// when they flipped the toggle.
    private var lastState: AppState = .idle

    func install() {
        installStatusItem()

        // Hot-toggle support — observe the "hide menu bar icon" pref so the
        // user sees the icon disappear / reappear without quitting the app.
        if hideObserver == nil {
            hideObserver = NotificationCenter.default.addObserver(
                forName: .hideMenuBarIconDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.applyHidePref()
                }
            }
        }
        // Reflect the current pref state immediately on first install.
        applyHidePref()
    }

    /// Add the status item to the menu bar if we don't already have one,
    /// honouring the "hide menu bar icon" pref.
    private func installStatusItem() {
        guard statusItem == nil else { return }
        if PreferencesStore.shared.hideMenuBarIcon { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = makeLogoIcon()
            button.toolTip = "CyphrWhispr"
            button.target = self
            button.action = #selector(toggleMenu(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("CyphrWhispr")
            installFileDropOverlay(on: button)
        }
        statusItem = item
        // Re-apply the last known state so tooltip/icon match what the
        // coordinator was last broadcasting.
        update(for: lastState)
    }

    func remove() {
        popover.close()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItem = nil
        if let token = hideObserver {
            NotificationCenter.default.removeObserver(token)
            hideObserver = nil
        }
    }

    /// Reconcile the visible status item with the user's "hide menu bar
    /// icon" preference. Called once on install and again whenever the
    /// pref flips.
    private func applyHidePref() {
        let shouldHide = PreferencesStore.shared.hideMenuBarIcon
        if shouldHide {
            popover.close()
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        } else {
            installStatusItem()
        }
    }

    func update(for state: AppState) {
        // Remember the latest broadcast even if the icon is currently
        // hidden — we'll re-apply it next time it comes back.
        let changed = lastState != state
        lastState = state
        if changed && popover.isShown { panel?.rootView = solarMenu() }
        guard let button = statusItem?.button else { return }
        switch state {
        case .loadingModel:
            button.image = makeLogoIcon()
            button.toolTip = "CyphrWhispr — loading model"
        case .finalizing, .injecting:
            button.image = makeLogoIcon()
            button.toolTip = "CyphrWhispr — finishing transcription"
        case .idle:
            button.image = makeLogoIcon()
            button.toolTip = "CyphrWhispr"
        case .spawning, .armed, .streaming:
            // Same filled logo, just a tooltip change. The pill window itself
            // is the primary "I'm recording" signal — duplicating that in the
            // menu bar with a different glyph would just be visual noise.
            button.image = makeLogoIcon()
            button.toolTip = "CyphrWhispr — listening"
        case .error(let message):
            button.image = makeIcon(symbolName: "exclamationmark.triangle.fill")
            button.image?.isTemplate = true
            button.toolTip = "CyphrWhispr — \(message)"
        }
    }

    // Both presentations use the same validated actions and keyboard equivalents.
    @objc private func toggleMenu(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.close()
            return
        }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            buildMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
            return
        }
        let controller = NSHostingController(rootView: solarMenu())
        panel = controller
        popover.contentViewController = controller
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.animates = false
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    private func solarMenu() -> SolarMenu {
        SolarMenu(menu: buildMenu()) { [weak self] in self?.popover.close() }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false  // we set `isEnabled` explicitly per item
        menu.delegate = self
        // Build once so the menu is populated even if `menuNeedsUpdate`
        // doesn't fire on initial install (e.g. AppKit only calls it on
        // user-initiated opens). Subsequent opens replace the contents.
        rebuildMenuItems(into: menu)
        return menu
    }

    /// NSMenuDelegate hook — fires immediately before the menu becomes
    /// visible each time the user clicks the status item. We always
    /// regenerate the full item list rather than diffing because the data
    /// shape (checkmarks across two submenus, a variable-length model
    /// list, a Copy item that may or may not exist) makes incremental
    /// updates more error-prone than it's worth. Rebuilding ~once per
    /// click is imperceptible.
    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        // The delegate method itself is nonisolated (per the AppKit
        // protocol), so hop to the main actor to touch our state.
        MainActor.assumeIsolated {
            rebuildMenuItems(into: menu)
        }
    }

    private func rebuildMenuItems(into menu: NSMenu) {
        menu.removeAllItems()
        let prefs = PreferencesStore.shared
        func add(_ title: String, _ action: Selector, key: String = "", value: String? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.representedObject = value
        }

        let status: String
        switch lastState {
        case .spawning, .armed, .streaming: status = "Listening"
        case .finalizing, .injecting: status = "Finishing"
        case .loadingModel: status = "Loading model"
        case .idle: status = "Ready"
        case .error: status = "Check setup"
        }
        let shortcut = KeyboardShortcuts.getShortcut(for: .toggleDictation)?.description
        if lastState == .idle && !PermissionsProbe().bothGranted {
            add("Review setup", #selector(openSetup), value: "Permissions")
        } else if case .error = lastState {
            add(status, #selector(openSetup), value: "Review access")
        } else {
            add(lastState == .idle && shortcut == nil ? "Set shortcut" : status,
                #selector(openShortcutSettings), value: shortcut ?? "Dictation")
        }
        switch lastState {
        case .spawning, .armed, .streaming, .finalizing, .injecting:
            add("Cancel dictation", #selector(cancelDictationTapped))
        default: break
        }
        menu.addItem(.separator())
        let activation = NSMenuItem(title: "Activation", action: nil, keyEquivalent: "")
        activation.representedObject = prefs.activationMode.displayName
        let modes = NSMenu()
        for mode in PreferencesStore.ActivationMode.allCases {
            let item = modes.addItem(withTitle: mode.displayName, action: #selector(pickMode(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
            item.state = prefs.activationMode == mode ? .on : .off
        }
        activation.submenu = modes
        menu.addItem(activation)
        addPillSizeMenu(to: menu)
        addModelSection(to: menu)
        addLanguageMenu(to: menu)
        menu.addItem(.separator())
        let hasTranscript = LastTranscriptStore.shared.lastTranscript != nil
        add("Copy last transcript", #selector(copyLastTranscriptTapped), key: hasTranscript ? "c" : "")
        menu.items.last?.isEnabled = hasTranscript
        add("Transcribe file…", #selector(transcribeFileTapped), key: "o")
        add("History…", #selector(historyTapped))
        menu.addItem(.separator())
        add("Settings…", #selector(settingsTapped), key: ",")
        menu.addItem(.separator())
        add("Quit CyphrWhispr", #selector(quitTapped), key: "q")
    }

    private func addLanguageMenu(to menu: NSMenu) {
        let prefs = PreferencesStore.shared
        let item = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        item.representedObject = prefs.dictationLanguageName
        let languages = NSMenu()
        func addChoice(_ name: String, code: String) {
            let choice = languages.addItem(withTitle: name, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = code
            choice.state = prefs.effectiveLanguageCode == code ? .on : .off
        }
        if prefs.activeModelSupportsLanguageChoice {
            addChoice("Auto-detect", code: TranscriptionLanguageMode.autoCode)
            addChoice("Auto per phrase (experimental)", code: TranscriptionLanguageMode.autoPerPhraseCode)
            languages.addItem(.separator())
            for language in TranscriptionLanguageCatalog.supported {
                addChoice(language.displayName, code: language.code)
            }
        } else {
            languages.autoenablesItems = false
            languages.addItem(withTitle: "English-only model", action: nil, keyEquivalent: "").isEnabled = false
            languages.addItem(withTitle: "Change model…", action: #selector(openModelsSettings), keyEquivalent: "").target = self
        }
        languages.addItem(.separator())
        languages.addItem(withTitle: "Dictation settings…", action: #selector(openShortcutSettings), keyEquivalent: "").target = self
        item.submenu = languages
        menu.addItem(item)
    }

    @objc private func pickLanguage(_ item: NSMenuItem) {
        guard let code = item.representedObject as? String else { return }
        PreferencesStore.shared.selectedLanguageCode = code
    }

    @objc private func pickMode(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let mode = PreferencesStore.ActivationMode(rawValue: raw) else { return }
        PreferencesStore.shared.activationMode = mode
    }

    @objc private func openSetup() { OnboardingWindowController.shared.show() }

    private func addModelSection(to menu: NSMenu) {
        let activeID = PreferencesStore.shared.activeModelID
        let switcherItem = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        switcherItem.representedObject = PreferencesStore.shared.activeModelName
        let switcherSubmenu = NSMenu(title: "Switch model")
        switcherSubmenu.autoenablesItems = false

        let downloaded = AppSupportPaths.downloadedModelIDs()
        if downloaded.isEmpty {
            let none = NSMenuItem(title: "No models installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            switcherSubmenu.addItem(none)
        } else {
            // Stable display order: catalog order first (matches the
            // Settings → Models list), then any custom/imported models
            // alphabetically at the bottom. The user's mental model
            // — "the order I see in Settings" — should match here.
            let catalogIDs = ModelCatalog.all.map(\.id)
            let orderedDownloaded: [String] =
                catalogIDs.filter { downloaded.contains($0) }
                + downloaded.subtracting(catalogIDs).sorted()

            for id in orderedDownloaded {
                let display = ModelCatalog.model(id: id)?.displayName ?? id
                let item = NSMenuItem(
                    title: display,
                    action: #selector(modelPicked(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = id
                item.state = (id == activeID) ? .on : .off
                switcherSubmenu.addItem(item)
            }
        }
        switcherSubmenu.addItem(.separator())
        let manageItem = NSMenuItem(
            title: "Manage models…",
            action: #selector(openModelsSettings),
            keyEquivalent: ""
        )
        manageItem.target = self
        switcherSubmenu.addItem(manageItem)

        switcherItem.submenu = switcherSubmenu
        menu.addItem(switcherItem)
    }

    private func addPillSizeMenu(to menu: NSMenu) {
        let parent = NSMenuItem(title: "Pill size", action: nil, keyEquivalent: "")
        parent.representedObject = PreferencesStore.shared.pillSize.rawValue.capitalized
        let sizes = NSMenu(title: parent.title)
        for size in PreferencesStore.PillSize.allCases {
            let item = sizes.addItem(withTitle: size.rawValue.capitalized,
                                     action: #selector(pickPillSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size.rawValue
            item.state = PreferencesStore.shared.pillSize == size ? .on : .off
        }
        sizes.addItem(.separator())
        sizes.addItem(withTitle: "Pill settings…", action: #selector(openPillSettings), keyEquivalent: "").target = self
        parent.submenu = sizes
        menu.addItem(parent)
    }

    @objc private func pickPillSize(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String,
              let size = PreferencesStore.PillSize(rawValue: raw) else { return }
        PreferencesStore.shared.pillSize = size
    }

    // MARK: - Action handlers

    @objc private func quitTapped() {
        onQuit?()
    }

    /// Open Settings via our manually-managed window controller.
    /// (We don't use SwiftUI's `Settings` scene + `showSettingsWindow:` action
    /// because it's flaky in accessory-activation apps with no key window.)
    @objc private func settingsTapped() {
        SettingsWindowController.shared.show()
    }

    /// Menu-item handler. Passes `nil` so the host presents an open panel —
    /// drag-onto-icon hits `onTranscribeFile` with the dragged URL instead.
    @objc private func transcribeFileTapped() {
        onTranscribeFile?(nil)
    }

    /// Pre-select the History tab via UserDefaults, then surface the
    /// Settings window. `@AppStorage("cw.settings.tab")` inside SettingsView
    /// observes UserDefaults, so the write before `.show()` takes effect
    /// on the next view evaluation — including when the window is already
    /// open and we're just bringing it forward.
    @objc private func historyTapped() { SettingsView.open(.history) }
    @objc private func openShortcutSettings() { SettingsView.open(.shortcut) }
    @objc private func openModelsSettings() { SettingsView.open(.models) }
    @objc private func openPillSettings() { SettingsView.open(.customization) }

    @objc private func copyLastTranscriptTapped() {
        LastTranscriptStore.shared.copyToPasteboard()
    }

    /// Model picker items carry the variant ID in `representedObject`.
    /// Writing to `prefs.activeModelID` flows through the existing Combine
    /// sink in `AppCoordinator.start()`, which triggers `switchModel(to:)`
    /// — same path the Settings → Models tab uses, so the menu pick
    /// gets the same hot-swap behaviour (cancels mid-session if recording,
    /// shows the loading-model state in the menu bar, etc.).
    @objc private func modelPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        PreferencesStore.shared.activeModelID = id
    }

    // MARK: - Drag-and-drop on the menu bar glyph
    //
    // The status item's button is an `NSStatusBarButton` we don't own and
    // can't subclass cleanly. We get drop support by overlaying a
    // transparent `NSView` that registers for file URL drags. `hitTest`
    // returns nil on the overlay so mouse clicks still reach the underlying
    // button (and its menu still opens). Drag events use a separate
    // dispatch path that doesn't consult `hitTest`, so file drops land on
    // the overlay.

    private func installFileDropOverlay(on button: NSStatusBarButton) {
        // Idempotent — if a previous overlay survived, leave it alone.
        if button.subviews.contains(where: { $0 is FileDropOverlayView }) { return }
        let overlay = FileDropOverlayView(frame: button.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.onAcceptedDrop = { [weak self] url in
            self?.onTranscribeFile?(url)
        }
        button.addSubview(overlay)
    }

    private func makeIcon(symbolName: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "CyphrWhispr")?
            .withSymbolConfiguration(config)
        return image ?? NSImage()
    }

    private func makeLogoIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 21, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(SolarMark().path(in: rect).cgPath)
            context.fillPath()
            // Keep the horizon legible even on a 1× menu bar.
            context.clear(CGRect(x: 10, y: 7.4, width: 11, height: 1.2))
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - File drop overlay

/// Transparent overlay subview that turns the menu-bar glyph into a drop
/// target for audio/video files. Filters dragged URLs via UTType so the
/// drop visually rejects non-media files (no `.copy` cursor badge appears
/// while dragging a random text file over the icon).
private final class FileDropOverlayView: NSView {
    /// Called once with the accepted file URL when a media-conforming file
    /// is dropped on the menu bar glyph.
    var onAcceptedDrop: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }

    /// Returning nil lets mouse clicks fall through to the underlying
    /// `NSStatusBarButton`, so the menu still opens normally. Drag-and-
    /// drop events use a separate dispatch path that doesn't consult
    /// `hitTest`, so the overlay still receives them.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.firstAcceptableURL(from: sender) != nil ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.firstAcceptableURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = Self.firstAcceptableURL(from: sender) else { return false }
        onAcceptedDrop?(url)
        return true
    }

    /// First audio/video URL on the dragging pasteboard, or nil if the
    /// drag carries no acceptable file. Dragging several files at once
    /// transcribes the first media file; non-media siblings are ignored.
    /// (Multi-file batching is a v2 concern — for now a single window per
    /// drop matches the "ad-hoc" framing.)
    private static func firstAcceptableURL(from sender: NSDraggingInfo) -> URL? {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: NSNumber(value: true)]
        ) as? [URL] ?? []
        return urls.first(where: { isMediaFile($0) })
    }

    private static func isMediaFile(_ url: URL) -> Bool {
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else {
            return false
        }
        // `.audio` covers mp3/m4a/wav/aiff/flac; `.movie` covers mp4/mov/m4v;
        // `.audiovisualContent` is the umbrella so we accept exotic
        // containers AVFoundation supports (e.g. caf, 3gp).
        return type.conforms(to: .audio)
            || type.conforms(to: .movie)
            || type.conforms(to: .audiovisualContent)
    }
}
