import AppKit
import Foundation
import SwiftUI

final class LineSplitter {
    private var buf = Data()

    func feed(_ d: Data) -> [String] {
        buf.append(d)
        var lines: [String] = []
        while let i = buf.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            lines.append(String(decoding: buf[buf.startIndex..<i], as: UTF8.self))
            buf = Data(buf[buf.index(after: i)...])
        }
        return lines
    }

    func flush() -> String? {
        guard !buf.isEmpty else { return nil }
        defer { buf = Data() }
        return String(decoding: buf, as: UTF8.self)
    }
}

@MainActor
final class SyncEngine: ObservableObject {
    @Published var settings: Settings { didSet { persist() } }
    @Published private(set) var hosts: [SSHHost] = []
    @Published private(set) var states: [String: RunState] = [:]
    @Published private(set) var routeStates: [UUID: RunState] = [:]
    @Published private(set) var reach: [String: Reach] = [:]
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var runRouteIDs: [UUID] = []
    @Published private(set) var wasCancelled = false
    @Published private(set) var running = false
    @Published private(set) var keyed: Set<String> = []

    private var current: Process?
    private var cancelled = false
    private var probing = false
    private var dryOverride: Bool?
    private static let defaultsKey = "macsync.settings"
    static let stageRoot = NSHomeDirectory() + "/Library/Caches/MacSync/stage"

    static let rsyncPath: String? = ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync", "/usr/bin/rsync"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let s = try? JSONDecoder().decode(Settings.self, from: d) {
            settings = s
        } else {
            settings = Settings()
        }
        reload()
    }

    // MARK: Hosts / reachability

    func reload() {
        hosts = SSHConfig.load()
        reach = reach.filter { k, _ in hosts.contains { $0.id == k } }
        refreshKeyed()
    }

    func refreshKeyed() {
        keyed = Set(hosts.map(\.id).filter(Keychain.has))
    }

    var onlineCount: Int {
        reach.values.filter { if case .online = $0 { return true } else { return false } }.count
    }

    var offlineCount: Int { reach.values.filter { $0 == .offline }.count }

    /// Nodes a route pushes to: its own picks (that still exist in ssh config), else the globally checked nodes.
    func targets(for r: Route, global: [String]) -> [String] {
        guard !r.toLocal else { return [] }
        let own = hosts.map(\.id).filter { r.destNodes.contains($0) }
        return own.isEmpty ? global : own
    }

    func transfers(_ routeIDs: [UUID], global: [String]) -> Int {
        settings.routes.filter { routeIDs.contains($0.id) }
            .reduce(0) { $0 + ($1.toLocal ? 1 : targets(for: $1, global: global).count) }
    }

    /// True when some pushing route has no nodes of its own, so the NODES-tab selection is required.
    func needsNodes(_ routeIDs: [UUID]) -> Bool {
        settings.routes.contains { routeIDs.contains($0.id) && !$0.toLocal && targets(for: $0, global: []).isEmpty }
    }

    func checkReachability() {
        guard !probing else { return }
        probing = true
        let ids = hosts.map(\.id)
        for id in ids where reach[id] == nil { reach[id] = .checking }
        Task {
            let results = await withTaskGroup(of: (String, Reach).self) { group -> [String: Reach] in
                for id in ids { group.addTask { (id, await Reachability.check(alias: id)) } }
                var out: [String: Reach] = [:]
                for await (id, r) in group { out[id] = r }
                return out
            }
            reach.merge(results) { $1 }
            probing = false
        }
    }

    // MARK: Selection / routes

    var selectedNodeIDs: [String] { hosts.map(\.id).filter { settings.selectedNodes.contains($0) } }
    var selectedRouteIDs: [UUID] { settings.routes.map(\.id).filter { settings.selectedRoutes.contains($0) } }

    func toggleNode(_ id: String) {
        if settings.selectedNodes.contains(id) { settings.selectedNodes.remove(id) } else { settings.selectedNodes.insert(id) }
    }

    func toggleRoute(_ id: UUID) {
        if settings.selectedRoutes.contains(id) { settings.selectedRoutes.remove(id) } else { settings.selectedRoutes.insert(id) }
    }

    func addRoute() {
        let r = Route(name: "ROUTE \(settings.routes.count + 1)")
        settings.routes.append(r)
        settings.selectedRoutes.insert(r.id)
    }

    func duplicateRoute(_ id: UUID) {
        guard let i = settings.routes.firstIndex(where: { $0.id == id }) else { return }
        var copy = settings.routes[i]
        copy.id = UUID()
        copy.name += " copy"
        settings.routes.insert(copy, at: i + 1)
        settings.selectedRoutes.insert(copy.id)
    }

    func removeRoute(_ id: UUID) {
        settings.routes.removeAll { $0.id == id }
        settings.selectedRoutes.remove(id)
        routeStates[id] = nil
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: Self.defaultsKey) }
    }

    // MARK: Command building

    private func localSource(_ r: Route) -> String {
        var s = r.source.trimmed
        if s == "~" || s.hasPrefix("~/") { s = NSHomeDirectory() + s.dropFirst() }
        if s.hasPrefix("-") { s = "./" + s }   // never let a path be parsed as an rsync option
        return s
    }

    private func stageDir(_ r: Route) -> String { Self.stageRoot + "/" + r.id.uuidString }

    private func sshCommand(_ host: String) -> String {
        var o = ["ssh", "-oConnectTimeout=10", "-oStrictHostKeyChecking=accept-new"]
        if !keyed.contains(host) { o.append("-oBatchMode=yes") }   // no stored secret: never hang on a prompt
        return o.joined(separator: " ")
    }

    private func rsyncArgs(_ r: Route, host: String, source: String) -> [String] {
        var a = ["-a", "-v"]
        if settings.compress { a.append("-z") }
        if dryOverride ?? settings.dryRun { a.append("-n") }
        if settings.deleteExtra { a.append("--delete") }
        a += ["-e", sshCommand(host), source, "\(host):\(r.destination.trimmed)"]
        return a
    }

    private func pullArgs(_ r: Route) -> [String] {
        let host = r.sourceHost.isEmpty ? "<origin>" : r.sourceHost
        var a = ["-a", "-v"]
        if settings.compress { a.append("-z") }
        // Staging is an exact mirror of the origin: --delete only ever touches our own cache dir.
        a += ["--delete", "-e", sshCommand(host), "\(host):\(r.source.trimmed)", stageDir(r) + "/"]
        return a
    }

    /// Keeps rsync's trailing-slash semantics after the pull: `dir/` = contents, `dir` = the folder itself.
    private func stagedSource(_ r: Route) -> String {
        let path = r.source.trimmed
        if path.hasSuffix("/") { return stageDir(r) + "/" }
        return stageDir(r) + "/" + (path as NSString).lastPathComponent
    }

    private func localDestPath(_ r: Route) -> String {
        var s = r.localPath.trimmed
        if s == "~" || s.hasPrefix("~/") { s = NSHomeDirectory() + s.dropFirst() }
        if s.hasPrefix("-") { s = "./" + s }
        return s.hasSuffix("/") ? s : s + "/"
    }

    /// Remote origin straight into a local folder (no staging).
    private func toLocalArgs(_ r: Route) -> [String] {
        let host = r.sourceHost.isEmpty ? "<origin>" : r.sourceHost
        var a = ["-a", "-v"]
        if settings.compress { a.append("-z") }
        if dryOverride ?? settings.dryRun { a.append("-n") }
        if settings.deleteExtra { a.append("--delete") }
        a += ["-e", sshCommand(host), "\(host):\(r.source.trimmed)", localDestPath(r)]
        return a
    }

    func preview(route r: Route, host: String?) -> String {
        func fmt(_ args: [String]) -> String {
            "rsync " + args.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
        }
        if r.toLocal { return fmt(toLocalArgs(r)) }
        let h = host ?? "<node>"
        if r.sourceRemote {
            return fmt(pullArgs(r)) + "\n" + fmt(rsyncArgs(r, host: h, source: stagedSource(r)))
        }
        return fmt(rsyncArgs(r, host: h, source: localSource(r)))
    }

    private func environment(for host: String?) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        if let host, Keychain.has(host), let exe = Bundle.main.executablePath {
            e["SSH_ASKPASS"] = exe
            e["SSH_ASKPASS_REQUIRE"] = "force"
            e["MACSYNC_ASKPASS_HOST"] = host
            if e["DISPLAY"] == nil { e["DISPLAY"] = ":0" }
        }
        return e
    }

    private func validate(_ r: Route) -> String? {
        guard !r.source.trimmed.isEmpty else { return "origin is empty" }
        if r.sourceRemote {
            guard hosts.contains(where: { $0.id == r.sourceHost }) else { return "pick an origin node" }
            guard r.source.trimmed != "/" else { return "refusing to mirror the remote root" }
        } else if !FileManager.default.fileExists(atPath: localSource(r)) {
            return "origin not found: \(localSource(r))"
        }
        if r.toLocal {
            guard !r.localPath.trimmed.isEmpty else { return "local folder is empty" }
            let dest = localDestPath(r)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dest, isDirectory: &isDir), isDir.boolValue else {
                return "local folder not found: \(dest)"
            }
            let std = (dest as NSString).standardizingPath
            if settings.deleteExtra && (std == "/" || std == NSHomeDirectory()) {
                return "refusing --delete into / or the home folder"
            }
        } else {
            guard !r.destination.trimmed.isEmpty else { return "destination is empty" }
        }
        return nil
    }

    // MARK: Run

    private var allRouteIDs: [UUID] { settings.routes.map(\.id) }
    private var allNodeIDs: [String] { hosts.map(\.id) }

    func canSync(routes: [UUID], nodes: [String]) -> Bool {
        !running && !routes.isEmpty && (!nodes.isEmpty || !needsNodes(routes))
    }

    var canSyncAll: Bool { canSync(routes: allRouteIDs, nodes: allNodeIDs) }

    func requestSyncAll(dry: Bool = false) {
        requestSync(routes: allRouteIDs, nodes: allNodeIDs, dry: dry)
    }

    func requestSync(routes: [UUID], nodes: [String], dry: Bool = false) {
        guard canSync(routes: routes, nodes: nodes) else { return }
        if settings.deleteExtra && !settings.dryRun && !dry {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "DELETE MODE ARMED"
            alert.informativeText = "--delete removes files at the destination (nodes or local folder) that do not exist in the origin, for \(routes.count) route(s). Use DRY RUN first to preview."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Sync & delete").hasDestructiveAction = true
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        sync(routes: routes, nodes: nodes, dry: dry ? true : nil)
    }

    /// Node routes are pushed to every node (routes × nodes); routes with a local destination run once.
    private func sync(routes routeIDs: [UUID], nodes ids: [String], dry: Bool? = nil) {
        guard !running, !routeIDs.isEmpty else { return }
        guard let rsync = Self.rsyncPath else { add("rsync not found.", .err); return }
        let routes = routeIDs.compactMap { id in settings.routes.first { $0.id == id } }
        guard routes.contains(where: { $0.toLocal || !targets(for: $0, global: ids).isEmpty }) else { return }

        runRouteIDs = routes.map(\.id)
        wasCancelled = false
        running = true
        cancelled = false
        dryOverride = dry
        let isDry = dry ?? settings.dryRun
        let allTargets = Set(routes.flatMap { targets(for: $0, global: ids) })
        allTargets.forEach { states[$0] = .queued }
        routes.forEach { routeStates[$0.id] = .queued }

        Task {
            defer { wasCancelled = cancelled; running = false; dryOverride = nil }
            var failedNodes = Set<String>()
            for r in routes {
                if cancelled { break }
                if let problem = validate(r) {
                    add("✘ \(r.title): \(problem)", .err)
                    routeStates[r.id] = .failed(problem)
                    continue
                }
                routeStates[r.id] = .running
                add("━━ ROUTE \(r.title)", .info)

                if r.toLocal {
                    add("⇣ \(r.sourceHost):\(r.source.trimmed) → \(localDestPath(r))\(isDry ? "  [DRY RUN]" : "")", .info)
                    let code = await exec(rsync, toLocalArgs(r), env: environment(for: r.sourceHost))
                    if cancelled { break }
                    routeStates[r.id] = code == 0 ? .ok : .failed("see console")
                    add(code == 0 ? "✔ \(r.title) done" : "✘ \(r.title) failed (exit \(code))", code == 0 ? .ok : .err)
                    continue
                }
                let nodes = targets(for: r, global: ids)
                if nodes.isEmpty {
                    add("⚠ \(r.title): no nodes selected, skipped", .err)
                    routeStates[r.id] = .idle
                    continue
                }

                var source = localSource(r)
                if r.sourceRemote {
                    guard await pull(r, rsync) else {
                        routeStates[r.id] = cancelled ? .idle : .failed("pull failed")
                        continue
                    }
                    source = stagedSource(r)
                }
                var routeOK = true
                for id in nodes {
                    if cancelled { break }
                    states[id] = .running
                    add("▶ \(id)\(isDry ? "  [DRY RUN]" : "")", .info)
                    let code = await exec(rsync, rsyncArgs(r, host: id, source: source), env: environment(for: id))
                    if cancelled { break }
                    if code != 0 { failedNodes.insert(id); routeOK = false }
                    states[id] = failedNodes.contains(id) ? .failed("see console") : .ok
                    add(code == 0 ? "✔ \(id) done" : "✘ \(id) failed (exit \(code))", code == 0 ? .ok : .err)
                }
                routeStates[r.id] = cancelled ? .idle : (routeOK ? .ok : .failed("see console"))
            }
            // Anything still pending (aborted or skipped) goes back to idle.
            for id in allTargets where states[id] == .queued || states[id] == .running { states[id] = .idle }
            for r in routes where routeStates[r.id] == .queued || routeStates[r.id] == .running { routeStates[r.id] = .idle }
            add(cancelled ? "■ aborted" : "■ finished", .info)
        }
    }

    /// Remote origin: mirror it into a local staging dir once, then push from there to every node.
    private func pull(_ r: Route, _ rsync: String) async -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: stageDir(r), withIntermediateDirectories: true)
        } catch {
            add("Cannot create staging dir: \(error.localizedDescription)", .err); return false
        }
        add("⇣ PULL \(r.sourceHost):\(r.source.trimmed) → local staging (always real, even in dry run)", .info)
        let code = await exec(rsync, pullArgs(r), env: environment(for: r.sourceHost))
        if code != 0 && !cancelled { add("✘ pull failed (exit \(code))", .err) }
        return code == 0 && !cancelled
    }

    func cancel() {
        cancelled = true
        current?.terminate()
    }

    /// ssh-copy-id equivalent using the Keychain password; the key travels via stdin, never via the command line.
    func installKey(host: String, pubKeyPath: String) async -> Bool {
        guard !running else { add("A sync is running.", .err); return false }
        guard Keychain.has(host) else { add("Save a password for \(host) first.", .err); return false }
        guard let raw = try? String(contentsOfFile: pubKeyPath, encoding: .utf8) else {
            add("Cannot read \(pubKeyPath)", .err); return false
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.contains("\n"), ["ssh-", "ecdsa-", "sk-"].contains(where: key.hasPrefix) else {
            add("\(pubKeyPath) is not a single public key line.", .err); return false
        }
        let remote = "umask 077; mkdir -p ~/.ssh; k=$(cat); touch ~/.ssh/authorized_keys; "
            + "grep -qxF \"$k\" ~/.ssh/authorized_keys || echo \"$k\" >> ~/.ssh/authorized_keys"
        let args = ["-oStrictHostKeyChecking=accept-new", "-oConnectTimeout=10",
                    "-oPubkeyAuthentication=no", "-oPreferredAuthentications=password,keyboard-interactive",
                    "-oNumberOfPasswordPrompts=1", host, remote]
        add("▶ installing \((pubKeyPath as NSString).lastPathComponent) on \(host)", .info)
        let code = await exec("/usr/bin/ssh", args, env: environment(for: host), stdin: Data((key + "\n").utf8))
        add(code == 0 ? "✔ key installed on \(host)" : "✘ key install failed (exit \(code))", code == 0 ? .ok : .err)
        return code == 0
    }

    // MARK: Process plumbing

    private func exec(_ exe: String, _ args: [String], env: [String: String], stdin: Data? = nil) async -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = env
        let out = Pipe()
        let inPipe = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe
        let splitter = LineSplitter()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            let lines = splitter.feed(d)
            Task { @MainActor in lines.forEach { self?.add($0, .out) } }
        }
        current = p
        return await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            p.terminationHandler = { [weak self] proc in
                out.fileHandleForReading.readabilityHandler = nil
                var lines = splitter.feed(out.fileHandleForReading.readDataToEndOfFile())
                if let tail = splitter.flush() { lines.append(tail) }
                let status = proc.terminationStatus
                Task { @MainActor in
                    lines.forEach { self?.add($0, .out) }
                    cont.resume(returning: status)
                }
            }
            do {
                try p.run()
                if let stdin {
                    inPipe.fileHandleForWriting.write(stdin)
                    try? inPipe.fileHandleForWriting.close()
                }
            } catch {
                out.fileHandleForReading.readabilityHandler = nil
                add("Cannot launch \(exe): \(error.localizedDescription)", .err)
                cont.resume(returning: -1)
            }
        }
    }

    func add(_ text: String, _ kind: LogLine.Kind) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        log.append(LogLine(text: text, kind: kind))
        if log.count > 3000 { log.removeFirst(500) }
    }

    func clearLog() { log.removeAll() }
}
