import AppKit
import SwiftUI

struct DashboardVisibility: NSViewRepresentable {
    let engine: SyncEngine

    func makeNSView(context: Context) -> Observer {
        Observer(engine: engine)
    }

    func updateNSView(_ view: Observer, context: Context) {}

    final class Observer: NSView {
        private let engine: SyncEngine

        init(engine: SyncEngine) {
            self.engine = engine
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(updateVisibility),
                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
                center.addObserver(self, selector: #selector(stopMonitoring),
                                   name: NSWindow.willCloseNotification, object: window)
            }
            updateVisibility()
        }

        @objc private func updateVisibility() {
            let visible = window?.occlusionState.contains(.visible) == true
            engine.setReachabilityMonitoring(visible)
        }

        @objc private func stopMonitoring() {
            engine.setReachabilityMonitoring(false)
        }
    }
}
