import AppKit
import SwiftUI
import Combine

/// Owns the session and status item independently of window visibility.
@MainActor final class RelayAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = RelayMacModel()
    private var mainWindow: NSWindow?
    private(set) var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var sharingObservation: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: 32)
        statusItem = item
        let image = NSImage(named: "RelayLogo")?.copy() as? NSImage
        // Preserve the supplied wide mark instead of stretching it into a square.
        if let image, image.size.width > 0 {
            image.size = NSSize(width: 24, height: 24 * image.size.height / image.size.width)
            image.isTemplate = true
        }
        item.button?.image = image ?? NSImage(systemSymbolName: "link", accessibilityDescription: "Relay")
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "Relay — Open controls"
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: RelayMenuBar(model: model) { [weak self] panel in
            self?.showWindow(panel: panel)
        })
        sharingObservation = Publishers.CombineLatest3(model.$sharing, model.$listeningPaused, model.$connected)
            .sink { [weak self] sharing, paused, connected in
                let playing = sharing && !paused
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                    self?.statusItem?.button?.animator().alphaValue = playing ? 1 : 0.65
                }
                let action = !connected ? "Connection controls" : !sharing ? "Start sharing" : paused ? "Resume listening" : "Pause listening"
                self?.statusItem?.button?.toolTip = "Relay — \(action). Right-click for menu."
                self?.statusItem?.button?.setAccessibilityLabel("Relay — \(action)")
            }
        model.start()
        showWindow()
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        switch RelayMenuBarAction.resolve(secondary: secondary, connected: model.connected) {
        case .menu: togglePopover()
        case .listening:
            popover.performClose(nil)
            model.toggleListening()
        }
    }

    private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    func showWindow(panel: String? = nil) {
        popover.performClose(nil)
        NSApp.setActivationPolicy(.regular)
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Relay"
            window.collectionBehavior = [.fullScreenNone, .fullScreenDisallowsTiling]
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.identifier = NSUserInterfaceItemIdentifier("relay.main")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: ContentView(model: model) { [weak self] in
                self?.mainWindow?.performClose(nil)
            })
            window.center()
            mainWindow = window
        }
        model.requestedPanel = panel
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        NSApp.setActivationPolicy(.accessory)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(); return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.transport.stopMacTestFixture()
        model.transport.disconnectPeer()
    }
}

/// Click routing is independent of view visibility and never connects implicitly.
enum RelayMenuBarAction: Equatable {
    case menu, listening
    static func resolve(secondary: Bool, connected: Bool) -> Self {
        secondary || !connected ? .menu : .listening
    }
}
