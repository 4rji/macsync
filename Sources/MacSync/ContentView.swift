import SwiftUI
import AppKit

private enum Tab { case routes, nodes }
private enum NodeFilter { case all, online, offline }

struct ContentView: View {
    @EnvironmentObject var engine: SyncEngine
    @State private var tab: Tab = .routes
    @State private var credHost: SSHHost?
    @State private var showConfirm = false
    @State private var pendingRoutes: [UUID] = []
    @State private var pendingNodes: [String] = []
    @State private var query = ""
    @State private var filter: NodeFilter = .all
    @FocusState private var searchFocused: Bool

    /// Gate for every sync action: real --delete runs need explicit confirmation.
    private func request(routes: [UUID], nodes: [String], dry: Bool = false) {
        guard !routes.isEmpty, !nodes.isEmpty || !engine.needsNodes(routes) else { return }
        if !dry && engine.settings.deleteExtra && !engine.settings.dryRun {
            pendingRoutes = routes
            pendingNodes = nodes
            showConfirm = true
        } else {
            engine.sync(routes: routes, nodes: nodes, dry: dry ? true : nil)
        }
    }

    var body: some View {
        ZStack {
            GridBackground()
            VStack(spacing: 14) {
                header
                tabBar
                Group {
                    if tab == .routes { routesPanel } else { nodesPanel }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                controlBar
                consolePanel
            }
            .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 30)
        }
        .frame(minWidth: 1020, minHeight: 780)
        .background {
            Button("") {
                tab = .nodes
                DispatchQueue.main.async { searchFocused = true }
            }
            .keyboardShortcut("f", modifiers: .command).opacity(0)
        }
        .task {
            while !Task.isCancelled {
                engine.checkReachability()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
        .sheet(item: $credHost) { CredentialsSheet(host: $0).environmentObject(engine) }
        .alert("DELETE MODE ARMED", isPresented: $showConfirm) {
            Button("Sync & delete", role: .destructive) { engine.sync(routes: pendingRoutes, nodes: pendingNodes) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("--delete removes files at the destination (nodes or local folder) that do not exist in the origin, for \(pendingRoutes.count) route(s). Use DRY RUN first to preview.")
        }
    }

    // MARK: Header / tabs

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 0) {
                    Text("MAC").foregroundColor(Neon.cyan)
                    Text("//").foregroundColor(Neon.magenta)
                    Text("SYNC").foregroundColor(Neon.yellow)
                }
                .font(Neon.mono(32, .black))
                .shadow(color: Neon.cyan.opacity(0.8), radius: 9)
                Text("RSYNC OVER SSH // ROUTE DISPATCH")
                    .font(Neon.mono(10)).tracking(3).foregroundColor(Neon.dim)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(engine.hosts.count) NODES IN ~/.ssh/config")
                    .font(Neon.mono(11, .bold)).foregroundColor(Neon.green)
                Text(SyncEngine.rsyncPath ?? "RSYNC NOT FOUND")
                    .font(Neon.mono(10)).foregroundColor(Neon.dim)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 10) {
            tabButton("ROUTES", "\(engine.selectedRouteIDs.count)/\(engine.settings.routes.count)", .routes, Neon.cyan)
            tabButton("NODES", "\(engine.selectedNodeIDs.count)/\(engine.hosts.count) · \(engine.onlineCount) online", .nodes, Neon.magenta)
            Spacer()
        }
    }

    private func tabButton(_ title: String, _ detail: String, _ t: Tab, _ color: Color) -> some View {
        Button { tab = t } label: {
            HStack(spacing: 8) {
                Text(title).font(Neon.mono(13, .black)).tracking(2)
                Text(detail).font(Neon.mono(10))
            }
        }
        .buttonStyle(NeonButtonStyle(color: color, filled: tab == t))
    }

    private func checkbox(_ on: Bool, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: on ? "checkmark.square.fill" : "square")
                .font(.system(size: 16))
                .foregroundColor(on ? color : Neon.dim)
                .shadow(color: on ? color : .clear, radius: 5)
        }.buttonStyle(.plain)
    }

    private func stateColor(_ s: RunState) -> Color {
        switch s {
        case .idle: return Color.white.opacity(0.25)
        case .queued: return Neon.magenta
        case .running: return Neon.yellow
        case .ok: return Neon.green
        case .failed: return Neon.red
        }
    }

    private func stateLabel(_ s: RunState) -> String? {
        switch s {
        case .idle: return nil
        case .queued: return "QUEUED"
        case .running: return "RUNNING"
        case .ok: return "OK"
        case .failed: return "FAILED"
        }
    }

    private func stateBadge(_ s: RunState) -> some View {
        Group {
            if let t = stateLabel(s) {
                Text(t).font(Neon.mono(9, .bold)).foregroundColor(stateColor(s))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(Rectangle().stroke(stateColor(s).opacity(0.8), lineWidth: 1))
            }
        }
    }

    // MARK: Routes tab

    private var routesPanel: some View {
        Panel(title: "ROUTES", color: Neon.cyan, accessory: {
            HStack(spacing: 8) {
                Button("ALL") { engine.settings.selectedRoutes = Set(engine.settings.routes.map(\.id)) }
                Button("NONE") { engine.settings.selectedRoutes = [] }
                Button("+ ADD ROUTE") { engine.addRoute() }
            }
            .buttonStyle(NeonButtonStyle(color: Neon.cyan))
            .controlSize(.small)
        }, content: {
            if engine.settings.routes.isEmpty {
                Text("No routes yet. Press + ADD ROUTE.").font(Neon.mono(12)).foregroundColor(Neon.dim)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach($engine.settings.routes) { $r in routeCard($r) }
                }
                .padding(.trailing, 4)
            }
        })
    }

    private func routeCard(_ route: Binding<Route>) -> some View {
        let r = route.wrappedValue
        let selected = engine.settings.selectedRoutes.contains(r.id)
        let state = engine.routeStates[r.id] ?? .idle
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                checkbox(selected, Neon.cyan) { engine.toggleRoute(r.id) }
                Circle().fill(stateColor(state)).frame(width: 9, height: 9)
                    .shadow(color: stateColor(state), radius: state == .running ? 8 : 3)
                TextField("", text: route.name, prompt: Text("route name").foregroundColor(Neon.dim))
                    .textFieldStyle(.plain).font(Neon.mono(14, .black)).foregroundColor(Neon.cyan)
                stateBadge(state)
                Spacer()
                Button { engine.duplicateRoute(r.id) } label: { Image(systemName: "plus.square.on.square") }
                    .buttonStyle(.plain).foregroundColor(Neon.dim).help("Duplicate route")
                Button { engine.removeRoute(r.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundColor(Neon.red.opacity(0.8)).help("Delete route")
            }
            HStack(spacing: 10) {
                Text("ORIGIN").font(Neon.mono(11, .bold)).foregroundColor(Neon.cyan).frame(width: 60, alignment: .leading)
                HStack(spacing: 4) {
                    Button("LOCAL") { route.sourceRemote.wrappedValue = false }
                        .buttonStyle(NeonButtonStyle(color: Neon.cyan, filled: !r.sourceRemote))
                    Button("REMOTE") { route.sourceRemote.wrappedValue = true }
                        .buttonStyle(NeonButtonStyle(color: Neon.cyan, filled: r.sourceRemote))
                }
                if r.sourceRemote {
                    NodePicker(selection: route.sourceHost, hosts: engine.hosts, reach: engine.reach)
                    NeonField(text: route.source, prompt: "/srv/data/   (path on the origin node)")
                } else {
                    NeonField(text: route.source, prompt: "~/project/   (trailing / = contents only)")
                    Button("BROWSE") { browse(into: route.source) }.buttonStyle(NeonButtonStyle(color: Neon.cyan))
                    Button("OPEN") { openInFinder(r.source) }
                        .buttonStyle(NeonButtonStyle(color: Neon.cyan))
                        .disabled(!pathExists(r.source))
                        .help("Show in Finder")
                }
            }
            HStack(spacing: 10) {
                Text("DEST").font(Neon.mono(11, .bold)).foregroundColor(Neon.magenta).frame(width: 60, alignment: .leading)
                if r.sourceRemote {
                    HStack(spacing: 4) {
                        Button("NODES") { route.destLocal.wrappedValue = false }
                            .buttonStyle(NeonButtonStyle(color: Neon.magenta, filled: !r.destLocal))
                        Button("LOCAL") { route.destLocal.wrappedValue = true }
                            .buttonStyle(NeonButtonStyle(color: Neon.magenta, filled: r.destLocal))
                    }
                }
                if r.toLocal {
                    NeonField(text: route.localPath, prompt: "~/Downloads/   (local folder, must exist)", color: Neon.magenta)
                    Button("BROWSE") { browse(into: route.localPath, foldersOnly: true) }
                        .buttonStyle(NeonButtonStyle(color: Neon.magenta))
                    Button("OPEN") { openInFinder(r.localPath) }
                        .buttonStyle(NeonButtonStyle(color: Neon.magenta))
                        .disabled(!pathExists(r.localPath))
                        .help("Open folder in Finder")
                } else {
                    MultiNodePicker(selection: route.destNodes, hosts: engine.hosts, reach: engine.reach)
                    NeonField(text: route.destination, prompt: "/var/www/project/   (path on each target node)", color: Neon.magenta)
                }
            }
            Text(engine.preview(route: r, host: engine.targets(for: r, global: engine.selectedNodeIDs).first))
                .font(Neon.mono(10)).foregroundColor(Neon.dim)
                .lineLimit(3).textSelection(.enabled)
        }
        .padding(12)
        .background(Chamfer(cut: 10).fill(selected ? Neon.cyan.opacity(0.05) : Color.white.opacity(0.02)))
        .overlay(Chamfer(cut: 10).stroke(selected ? Neon.cyan.opacity(0.6) : Color.white.opacity(0.1), lineWidth: 1))
    }

    private func browse(into path: Binding<String>, foldersOnly: Bool = false) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = !foldersOnly
        p.canCreateDirectories = foldersOnly
        p.allowsMultipleSelection = false
        if p.runModal() == .OK, let url = p.url { path.wrappedValue = url.path }
    }

    private func expandedPath(_ raw: String) -> String? {
        var s = raw.trimmed
        if s.isEmpty { return nil }
        if s == "~" || s.hasPrefix("~/") { s = NSHomeDirectory() + s.dropFirst() }
        return s
    }

    private func pathExists(_ raw: String) -> Bool {
        expandedPath(raw).map { FileManager.default.fileExists(atPath: $0) } ?? false
    }

    /// Folder: open it in Finder. File: reveal it selected.
    private func openInFinder(_ raw: String) {
        guard let p = expandedPath(raw) else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            NSWorkspace.shared.open(URL(fileURLWithPath: p))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        }
    }

    // MARK: Nodes tab

    /// fzf-style: live fuzzy filter, best match first.
    private var visibleHosts: [SSHHost] {
        let pool = engine.hosts.filter(passesFilter)
        let q = query.trimmed
        if q.isEmpty { return pool }
        var scored: [(order: Int, score: Int, host: SSHHost)] = []
        for (i, h) in pool.enumerated() {
            if let s = Fuzzy.match(q, in: h.id + " " + h.detail) { scored.append((i, s, h)) }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        return scored.map(\.host)
    }

    private func passesFilter(_ h: SSHHost) -> Bool {
        let r = engine.reach[h.id]
        switch filter {
        case .all: return true
        case .online: if case .online = r { return true } else { return false }
        case .offline: return r == .offline
        }
    }

    private func filterChip(_ title: String, _ count: Int, _ f: NodeFilter, _ color: Color) -> some View {
        Button("\(title) \(count)") { filter = f }
            .buttonStyle(NeonButtonStyle(color: color, filled: filter == f))
    }

    private func highlighted(_ s: String) -> AttributedString {
        var out = AttributedString(s)
        let hits = Fuzzy.positions(query, in: s)
        guard !hits.isEmpty else { return out }
        var idx = out.startIndex
        for i in 0..<s.count {
            let next = out.characters.index(after: idx)
            if hits.contains(i) { out[idx..<next].foregroundColor = Neon.yellow }
            idx = next
        }
        return out
    }

    private func searchBar(_ count: Int) -> some View {
        HStack(spacing: 6) {
            Text("›").font(Neon.mono(14, .black)).foregroundColor(Neon.cyan)
            TextField("", text: $query, prompt: Text("search nodes  (⌘F)").foregroundColor(Neon.dim))
                .textFieldStyle(.plain).font(Neon.mono(12)).foregroundColor(.white)
                .focused($searchFocused)
            Text("\(count)/\(engine.hosts.count)").font(Neon.mono(10)).foregroundColor(Neon.dim)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundColor(Neon.dim)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(width: 280)
        .background(Neon.bg.opacity(0.85))
        .overlay(Rectangle().stroke((searchFocused ? Neon.cyan : Neon.magenta).opacity(0.7), lineWidth: 1))
        .onExitCommand { query = "" }
    }

    private var nodesPanel: some View {
        let shown = visibleHosts
        return Panel(title: "NODES", color: Neon.magenta, accessoryLeading: true, accessory: {
            HStack(spacing: 8) {
                searchBar(shown.count)
                filterChip("ALL", engine.hosts.count, .all, Neon.magenta)
                filterChip("ONLINE", engine.onlineCount, .online, Neon.green)
                filterChip("OFFLINE", engine.offlineCount, .offline, Neon.red)
                Spacer()
                Button("CHECK ALL") { engine.settings.selectedNodes.formUnion(shown.map(\.id)) }
                    .help("Check every node currently shown")
                Button("UNCHECK") { engine.settings.selectedNodes.subtract(shown.map(\.id)) }
                    .help("Uncheck every node currently shown")
                Button { engine.reload(); engine.checkReachability() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload ~/.ssh/config and re-check online status")
            }
            .buttonStyle(NeonButtonStyle(color: Neon.magenta))
            .controlSize(.small)
        }, content: {
            if shown.isEmpty {
                Text(engine.hosts.isEmpty ? "No concrete Host entries found in ~/.ssh/config" : "No nodes match the current search / filter")
                    .font(Neon.mono(12)).foregroundColor(Neon.dim)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(shown) { nodeRow($0) }
                }
                .padding(.trailing, 4)
            }
        })
    }

    private func reachStyle(_ r: Reach) -> (Color, String, String) {
        switch r {
        case .online(let ms): return (Neon.green, "ONLINE \(ms)ms", "TCP connect to the SSH port succeeded")
        case .offline: return (Neon.red, "OFFLINE", "No TCP answer on the SSH port")
        case .checking: return (Neon.yellow, "CHECKING", "Probing…")
        case .proxied: return (Neon.cyan, "VIA PROXY", "Behind ProxyJump/ProxyCommand: direct check skipped")
        case .unknown: return (Neon.dim, "UNKNOWN", "Could not resolve the host with ssh -G")
        }
    }

    private func nodeRow(_ h: SSHHost) -> some View {
        let selected = engine.settings.selectedNodes.contains(h.id)
        let (rc, rtext, rhelp) = reachStyle(engine.reach[h.id] ?? .unknown)
        let state = engine.states[h.id] ?? .idle
        return HStack(spacing: 10) {
            checkbox(selected, Neon.magenta) { engine.toggleNode(h.id) }
            HStack(spacing: 5) {
                Circle().fill(rc).frame(width: 9, height: 9).shadow(color: rc, radius: 4)
                Text(rtext).font(Neon.mono(10, .bold)).foregroundColor(rc)
            }
            .frame(width: 110, alignment: .leading)
            .help(rhelp)

            VStack(alignment: .leading, spacing: 1) {
                Text(highlighted(h.id)).font(Neon.mono(13, .bold)).foregroundColor(.white)
                Text(h.detail).font(Neon.mono(10)).foregroundColor(Neon.dim)
            }
            Spacer()
            stateBadge(state)
            Button { credHost = h } label: {
                Image(systemName: engine.keyed.contains(h.id) ? "key.fill" : "key")
                    .foregroundColor(engine.keyed.contains(h.id) ? Neon.yellow : Neon.dim)
            }
            .buttonStyle(.plain)
            .help("Credentials")
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Chamfer(cut: 8).fill(selected ? Neon.magenta.opacity(0.07) : Color.white.opacity(0.02)))
        .overlay(Chamfer(cut: 8).stroke(selected ? Neon.magenta.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: Controls

    private var controlBar: some View {
        let routes = engine.selectedRouteIDs
        let nodes = engine.selectedNodeIDs
        let allRoutes = engine.settings.routes.map(\.id)
        let allNodes = engine.hosts.map(\.id)
        return HStack(spacing: 16) {
            Toggle("DRY RUN", isOn: $engine.settings.dryRun).toggleStyle(NeonToggle(color: Neon.green))
            Toggle("--DELETE", isOn: $engine.settings.deleteExtra).toggleStyle(NeonToggle(color: Neon.red))
            Toggle("COMPRESS", isOn: $engine.settings.compress).toggleStyle(NeonToggle(color: Neon.cyan))
            Text("\(routes.count) ROUTES · \(engine.transfers(routes, global: nodes)) TRANSFERS")
                .font(Neon.mono(11, .bold)).foregroundColor(Neon.dim)
            Spacer()
            if engine.running {
                Button("■ ABORT") { engine.cancel() }.buttonStyle(NeonButtonStyle(color: Neon.red, filled: true))
            }
            Button("SYNC SELECTED") { request(routes: routes, nodes: nodes) }
                .buttonStyle(NeonButtonStyle(color: Neon.cyan, filled: true))
                .disabled(engine.running || routes.isEmpty || (nodes.isEmpty && engine.needsNodes(routes)))
            Button("RUN-DRY") { request(routes: allRoutes, nodes: allNodes, dry: true) }
                .buttonStyle(NeonButtonStyle(color: Neon.green, filled: true))
                .disabled(engine.running || allRoutes.isEmpty || (allNodes.isEmpty && engine.needsNodes(allRoutes)))
            Button("SYNC ALL") { request(routes: allRoutes, nodes: allNodes) }
                .buttonStyle(NeonButtonStyle(color: Neon.yellow, filled: true))
                .disabled(engine.running || allRoutes.isEmpty || (allNodes.isEmpty && engine.needsNodes(allRoutes)))
        }
    }

    // MARK: Console

    private var consolePanel: some View {
        Panel(title: "CONSOLE", color: Neon.green, accessory: {
            Button("CLEAR") { engine.clearLog() }
                .buttonStyle(NeonButtonStyle(color: Neon.green)).controlSize(.small)
        }, content: {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(engine.log) { l in
                            Text(l.text).font(Neon.mono(11)).foregroundColor(logColor(l.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled).id(l.id)
                        }
                    }
                }
                .onChange(of: engine.log.count) { _ in
                    if let last = engine.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .frame(height: 170)
        })
    }

    private func logColor(_ k: LogLine.Kind) -> Color {
        switch k {
        case .info: return Neon.cyan
        case .out: return Color.white.opacity(0.75)
        case .err: return Neon.red
        case .ok: return Neon.green
        }
    }
}
