import SwiftUI
import AppKit

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusMenu = StatusMenuController()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MacSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var engine = SyncEngine()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
        // Ignore the restored frame: it may sit on another (or disconnected) monitor.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Self.moveToPointerScreen() }
    }

    private static func moveToPointerScreen() {
        let mouse = NSEvent.mouseLocation
        guard let vis = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame
        else { return }
        for w in NSApp.windows where w.isVisible && w.canBecomeMain {
            var f = w.frame
            f.size.width = min(f.width, vis.width)
            f.size.height = min(f.height, vis.height)
            f.origin = CGPoint(x: vis.midX - f.width / 2, y: vis.midY - f.height / 2)
            w.setFrame(f, display: true)
            w.makeKeyAndOrderFront(nil)
        }
    }

    var body: some Scene {
        Window("MacSync", id: "dashboard") {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.statusMenu.install(engine: engine) {
                        openWindow(id: "dashboard")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
    }
}
