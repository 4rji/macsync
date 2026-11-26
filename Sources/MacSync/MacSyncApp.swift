import SwiftUI
import AppKit

struct MacSyncApp: App {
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
        for w in NSApp.windows where w.canBecomeMain {
            var f = w.frame
            f.size.width = min(f.width, vis.width)
            f.size.height = min(f.height, vis.height)
            f.origin = CGPoint(x: vis.midX - f.width / 2, y: vis.midY - f.height / 2)
            w.setFrame(f, display: true)
            w.makeKeyAndOrderFront(nil)
        }
    }

    var body: some Scene {
        WindowGroup("MacSync") {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
    }
}
