import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusMenuController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private var item: NSStatusItem?
    private var runObserver: AnyCancellable?
    private var closeTask: Task<Void, Never>?
    private var followingRun = false

    func install(engine: SyncEngine, openDashboard: @escaping () -> Void) {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        item.button?.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "MacSync")
        item.button?.target = self
        item.button?.action = #selector(toggle)

        popover.behavior = .transient
        popover.delegate = self
        let panel = StatusMenu(engine: engine, sync: { [weak self] in
            self?.startSync(engine)
        }, openDashboard: { [weak self] in
            self?.popover.performClose(nil)
            openDashboard()
        })
        popover.contentViewController = NSHostingController(rootView: panel)
        runObserver = engine.$running.removeDuplicates().sink { [weak self] running in
            guard let self else { return }
            self.closeTask?.cancel()
            if !running && self.followingRun {
                self.closeTask = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                    self.popover.performClose(nil)
                }
            }
        }
    }

    @objc private func toggle() {
        guard let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func startSync(_ engine: SyncEngine) {
        closeTask?.cancel()
        popover.behavior = .applicationDefined
        followingRun = true
        engine.requestSyncAll()
        if !engine.running {
            followingRun = false
            popover.behavior = .transient
        }
    }

    func popoverDidClose(_ notification: Notification) {
        closeTask?.cancel()
        followingRun = false
        popover.behavior = .transient
    }
}

private struct StatusMenu: View {
    @ObservedObject var engine: SyncEngine
    let sync: () -> Void
    let openDashboard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                (Text("MAC").foregroundColor(Neon.cyan)
                 + Text("//").foregroundColor(Neon.magenta)
                 + Text("SYNC").foregroundColor(Neon.yellow))
                    .font(Neon.mono(22, .black))
                Spacer()
                Button("QUIT") { NSApp.terminate(nil) }
                    .buttonStyle(NeonButtonStyle(color: Neon.magenta))
                    .keyboardShortcut("q")
            }
            Panel(title: "SYNC STATUS", color: Neon.cyan) {
                progress
            }
            HStack {
                Button("OPEN MACSYNC", action: openDashboard)
                    .buttonStyle(NeonButtonStyle(color: Neon.cyan))
                Spacer()
                Button("SYNC ALL", action: sync)
                    .buttonStyle(NeonButtonStyle(color: Neon.yellow, filled: true))
                    .disabled(!engine.canSyncAll)
            }
        }
        .padding(16)
        .frame(width: 350)
        .background(GridBackground())
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var progress: some View {
        let total = engine.runRouteIDs.count
        if total == 0 {
            Text("Ready").foregroundColor(Neon.dim).font(Neon.mono(12))
        } else {
            let states = engine.runRouteIDs.compactMap { engine.routeStates[$0] }
            let failed = states.filter { if case .failed = $0 { return true }; return false }.count
            let processed = failed + states.filter { $0 == .ok }.count
            let result = engine.wasCancelled ? "Aborted" : (failed > 0 ? "Finished · \(failed) failed" : "Finished")
            HStack {
                Text(engine.running ? "Syncing…" : result)
                Spacer()
                Text("\(processed)/\(total) routes")
            }
            .font(Neon.mono(12, .bold))
            .foregroundColor(engine.running ? Neon.yellow : (failed > 0 || engine.wasCancelled ? Neon.red : Neon.green))
            ProgressView(value: Double(processed), total: Double(total)).tint(Neon.cyan)
            if let line = engine.log.last {
                Text(line.text)
                    .font(Neon.mono(11)).foregroundColor(.white)
                    .lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            }
        }
    }
}
