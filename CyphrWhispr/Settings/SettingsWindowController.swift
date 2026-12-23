import AppKit
import SwiftUI

/// Manages the Settings window manually instead of relying on SwiftUI's
/// `Settings` scene + `showSettingsWindow:` selector. That selector is fragile
/// in `.accessory` (no-dock) apps because there's no key window to walk the
/// responder chain from, and on some macOS releases the action is silently
/// dropped. Hosting our own NSWindow + NSHostingController is 30 lines of code
/// and Just Works.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    /// Present after the menu has finished tracking, when it can no longer
    /// return focus to the previous app as it closes.
    func show() {
        DispatchQueue.main.async { [weak self] in
            self?.present()
        }
    }

    private func present() {
        let window = self.window ?? makeWindow()
        self.window = window
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }

        // A retained window can be open on another Space. Order it in again
        // so moveToActiveSpace applies to repeated requests as well.
        if window.isVisible && !window.isOnActiveSpace && !window.styleMask.contains(.fullScreen) {
            window.orderOut(nil)
        }
        if !window.styleMask.contains(.fullScreen),
           let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main {
            let frame = Self.visibleFrame(for: window.frame, on: screen.visibleFrame)
            if frame != window.frame { window.setFrame(frame, display: false) }
        }

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // Menu-bar apps can still be inactive while activation is pending.
        if !NSApp.isActive { window.orderFrontRegardless() }
    }

    /// Keep a valid manual placement. Recover a window saved on a different
    /// display, including one whose coordinates are now outside the desktop.
    static func visibleFrame(for saved: NSRect, on screen: NSRect) -> NSRect {
        let width = min(saved.width, screen.width)
        let height = min(saved.height, screen.height)
        if !screen.intersects(saved) {
            return NSRect(x: screen.midX - width / 2, y: screen.midY - height / 2,
                          width: width, height: height)
        }
        return NSRect(x: max(screen.minX, min(saved.minX, screen.maxX - width)),
                      y: max(screen.minY, min(saved.minY, screen.maxY - height)),
                      width: width, height: height)
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(
            rootView: SettingsView()
                .environmentObject(PreferencesStore.shared)
        )
        let window = NSWindow(contentViewController: host)
        window.title = "CyphrWhispr — Settings"
        // .resizable lets the user drag the window edges; .fullSizeContentView
        // lets the SwiftUI content extend up under the transparent titlebar.
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // The sidebar background extends under the native traffic lights.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(SettingsDesign.pageBackground)
        window.isMovableByWindowBackground = true
        // Hard floor on size — the sidebar (218pt) + content panel needs at
        // least 880pt wide before rows start to feel cramped.
        window.minSize = NSSize(width: 880, height: 600)
        // Ideal first-launch size if no autosave entry exists yet. The
        // sidebar refactor needs more horizontal room than the old segmented
        // tab layout did.
        window.setContentSize(NSSize(width: 960, height: 720))
        window.center()
        // Autosaves position AND size between launches — the user's preferred
        // window dimensions stick even after a quit/relaunch.
        window.setFrameAutosaveName("CyphrWhisprSettingsWindow")
        return window
    }
}
