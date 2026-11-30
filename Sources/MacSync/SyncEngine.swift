import AppKit
import Combine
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

private struct CommandResult {
    let code: Int32
    let diagnostic: String?

    /// `ssh`: the endpoint reached over SSH, blamed for connection errors.
    /// `readsOrigin` / `writesDestination`: the command touches the route's real endpoint, not the staging copy.
    func failure(for route: Route, host: String, ssh: RouteEndpoint?,
                 readsOrigin: Bool, writesDestination: Bool) -> SyncFailure? {
        guard code != 0 else { return nil }
        let detail = diagnostic ?? "rsync exited with status \(code). See the console for details."
        let line = detail.lowercased()
        var end: RouteEndpoint?
        if line.hasPrefix("ssh:") || line.contains("host key verification failed") ||
            (code == 255 && line.contains("permission denied")) {
            end = ssh
        } else if ["no such file", "permission denied", "no space left", "read-only file system",
                   "not a directory", "operation not permitted"].contains(where: line.contains) {
            if line.hasPrefix("rsync: [sender]") {
                end = readsOrigin ? .origin : nil
            } else if line.hasPrefix("rsync: [receiver]") || line.hasPrefix("rsync: [generator]") {
                end = writesDestination ? .destination : nil
            } else {
                // Some rsync versions report a pathname without a sender/receiver tag.
                func mentions(_ path: String) -> Bool {
                    let path = path.trimmed
                    guard path.hasPrefix("/"), path != "/" else { return false }
                    let dir = path.hasSuffix("/") ? String(path.dropLast()) : path
                    return ["\"\(dir)\"", "\"\(dir)/", ": \(dir):", ": \(dir)/"].contains(where: detail.contains)
                }
                let source = mentions(route.source)
                let destination = mentions(route.toLocal ? route.localPath : route.destination)
                if source != destination {
                    if source && readsOrigin { end = .origin }
                    if destination && writesDestination { end = .destination }
                }
            }
        }
        return SyncFailure(endpoint: end, reason: "\(host) · \(detail)", attemptedRoute: route)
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
    private var reachabilityTask: Task<Void, Never>?
    private var volumeChanges: AnyCancellable?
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
        let center = NSWorkspace.shared.notificationCenter
        volumeChanges = center.publisher(for: NSWorkspace.didMountNotification)
            .merge(with: center.publisher(for: NSWorkspace.didUnmountNotification),
                   center.publisher(for: NSWorkspace.didRenameVolumeNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: Hosts / reachability

    func reload() {
        hosts = SSHConfig.load()
        reach = reach.filter { k, _ in hosts.contains { $0.id == k } }
        refreshKeyed()
        if reachabilityTask != nil {
            setReachabilityMonitoring(false)
            setReachabilityMonitoring(true)
        }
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

    func setReachabilityMonitoring(_ visible: Bool) {
        guard visible else {
            reachabilityTask?.cancel()
            reachabilityTask = nil
            return
        }
        guard reachabilityTask == nil else { return }
        reachabilityTask = Task {
            while !Task.isCancelled {
                await checkReachability()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func checkReachability() async {
        let ids = hosts.map(\.id)
        for id in ids where reach[id] == nil { reach[id] = .checking }
        await withTaskGroup(of: (String, Reach).self) { group in
            for id in ids {
                group.addTask { (id, await Reachability.check(alias: id)) }
            }
            var results: [String: Reach] = [:]
            for await (id, result) in group { results[id] = result }
            if !Task.isCancelled { reach.merge(results) { $1 } }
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

    private func sshOptions(_ host: String) -> [String] {
        var o = ["-oConnectTimeout=10", "-oStrictHostKeyChecking=accept-new"]
        if !keyed.contains(host) { o.append("-oBatchMode=yes") }   // no stored secret: never hang on a prompt
        return o
    }

    private func sshCommand(_ host: String) -> String { (["ssh"] + sshOptions(host)).joined(separator: " ") }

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

    /// Local destination folder: pulled straight from a remote origin or copied from a local one (no staging).
    private func localDestArgs(_ r: Route) -> [String] {
        var a = ["-a", "-v"]
        if settings.compress && r.sourceRemote { a.append("-z") }
        if dryOverride ?? settings.dryRun { a.append("-n") }
        if settings.deleteExtra { a.append("--delete") }
        if r.sourceRemote {
            let host = r.sourceHost.isEmpty ? "<origin>" : r.sourceHost
            a += ["-e", sshCommand(host), "\(host):\(r.source.trimmed)"]
        } else {
            a.append(localSource(r))
        }
        a.append(localDestPath(r))
        return a
    }

    /// Quotes a remote path for the remote shell and keeps a leading `~` expandable.
    private func remoteShellPath(_ raw: String) -> String {
        var path = raw.trimmed
        var home = ""
        if path == "~" { return "~" }
        if path.hasPrefix("~/") {
            home = "~/"
            path.removeFirst(2)
            if path.isEmpty { return home }
        } else if path.hasPrefix("-") {
            path = "./" + path   // never let a path be parsed as an rsync option
        }
        return home + "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Origin and destination on the same node: rsync runs there, so no data passes through this Mac.
    private func sameHostArgs(_ r: Route, host: String) -> [String] {
        var cmd = ["rsync", "-a", "-v"]
        if dryOverride ?? settings.dryRun { cmd.append("-n") }
        if settings.deleteExtra { cmd.append("--delete") }
        cmd += [remoteShellPath(r.source), remoteShellPath(r.destination)]
        return sshOptions(host) + [host, cmd.joined(separator: " ")]
    }

    func preview(route r: Route, host: String?) -> String {
        func fmt(_ tool: String, _ args: [String]) -> String {
            tool + " " + args.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
        }
        if r.toLocal { return fmt("rsync", localDestArgs(r)) }
        let h = host ?? "<node>"
        if r.sourceRemote {
            if h == r.sourceHost { return fmt("ssh", sameHostArgs(r, host: h)) }
            return fmt("rsync", pullArgs(r)) + "\n" + fmt("rsync", rsyncArgs(r, host: h, source: stagedSource(r)))
        }
        return fmt("rsync", rsyncArgs(r, host: h, source: localSource(r)))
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

    private func originProblem(_ r: Route) -> String? {
        guard !r.source.trimmed.isEmpty else { return "Enter a source path." }
        if r.sourceRemote {
            guard hosts.contains(where: { $0.id == r.sourceHost }) else { return "Choose an SSH host for the source." }
            guard r.source.trimmed != "/" else { return "Choose a folder below the remote root (/)." }
        } else if !FileManager.default.fileExists(atPath: localSource(r)) {
            return missingPath(localSource(r))
        }
        return nil
    }

    private func missingPath(_ path: String) -> String {
        let parts = (path as NSString).pathComponents
        if parts.starts(with: ["/", "Volumes"]), parts.count >= 3 {
            let volume = "/Volumes/" + parts[2]
            if !FileManager.default.fileExists(atPath: volume) {
                return "Volume \(volume) is unavailable. Connect or mount it to use this route."
            }
        }
        return "Local path not found: \(path)"
    }

    private func destinationProblem(_ r: Route, nodes: [String]) -> String? {
        guard r.toLocal else {
            guard !r.destination.trimmed.isEmpty else { return "Enter a path on the destination node." }
            if r.sourceRemote, nodes.contains(r.sourceHost),
               let clash = overlapProblem(source: remoteKey(r.source), destination: remoteKey(r.destination)) {
                return "\(clash) on \(r.sourceHost)."
            }
            return nil
        }
        guard !r.localPath.trimmed.isEmpty else { return "Choose a local destination folder." }
        let dest = URL(fileURLWithPath: localDestPath(r)).path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dest, isDirectory: &isDir) else { return missingPath(dest) }
        guard isDir.boolValue else { return "\(dest) is a file. Choose a folder." }
        let std = (dest as NSString).standardizingPath
        if settings.deleteExtra && (std == "/" || std == NSHomeDirectory()) {
            return "Choose a folder other than / or your home folder when using --delete."
        }
        if !r.sourceRemote,
           let clash = overlapProblem(source: (localSource(r) as NSString).resolvingSymlinksInPath,
                                      destination: (dest as NSString).resolvingSymlinksInPath) {
            return clash + "."
        }
        return nil
    }

    /// Normalizes a remote path relative to the remote home so two paths on one node compare as text.
    private func remoteKey(_ raw: String) -> String {
        var p = raw.trimmed
        if !p.hasPrefix("/") && !p.hasPrefix("~") { p = "~/" + p }
        return (p as NSString).standardizingPath
    }

    /// Copies on one machine: a destination equal to the origin, or inside it, would copy the tree into itself.
    private func overlapProblem(source: String, destination: String) -> String? {
        if destination == source { return "Origin and destination are the same folder" }
        if destination.hasPrefix(source == "/" ? "/" : source + "/") { return "Destination is inside the origin folder" }
        return nil
    }

    func endpointStatus(_ endpoint: RouteEndpoint, route r: Route, nodes: [String]) -> EndpointStatus {
        let issue = endpoint == .origin ? originProblem(r) : destinationProblem(r, nodes: nodes)
        if let issue { return .problem(issue) }
        if case .failed(let failure) = routeStates[r.id], failure.attemptedRoute == r, failure.endpoint == endpoint {
            return .problem("Last sync · \(failure.reason)")
        }
        if endpoint == .origin && !r.sourceRemote { return .available("Local source exists.") }
        if endpoint == .destination && r.toLocal { return .available("Local destination folder exists.") }
        let peers = endpoint == .origin ? [r.sourceHost] : nodes
        guard !peers.isEmpty else { return .unknown("Choose destination nodes, or use Sync All for every node.") }
        let offline = peers.filter { reach[$0] == .offline }
        if !offline.isEmpty { return .problem("SSH port unreachable on " + offline.joined(separator: ", ")) }
        let allOnline = peers.allSatisfy { host in
            if case .online = reach[host] { return true }
            return false
        }
        if allOnline {
            return .available("SSH reachable. The remote path is checked during sync.")
        }
        return .unknown("SSH reachability unconfirmed. The remote path is checked during sync.")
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
            var failedNodes: [String: SyncFailure] = [:]
            for r in routes {
                if cancelled { break }
                let nodes = targets(for: r, global: ids)
                let issues = [originProblem(r).map { SyncFailure(endpoint: .origin, reason: $0) },
                              destinationProblem(r, nodes: nodes).map { SyncFailure(endpoint: .destination, reason: $0) }]
                    .compactMap { $0 }
                if let first = issues.first {
                    for issue in issues { add("✘ \(r.title) · \(issue.summary)", .err) }
                    routeStates[r.id] = .failed(first)
                    continue
                }
                routeStates[r.id] = .running
                add("━━ ROUTE \(r.title)", .info)

                if r.toLocal {
                    let from = r.sourceRemote ? "\(r.sourceHost):\(r.source.trimmed)" : localSource(r)
                    add("⇣ \(from) → \(localDestPath(r))\(isDry ? "  [DRY RUN]" : "")", .info)
                    let env = environment(for: r.sourceRemote ? r.sourceHost : nil)
                    let result = await exec(rsync, localDestArgs(r), env: env)
                    if cancelled { break }
                    let failure = result.failure(for: r, host: r.sourceRemote ? r.sourceHost : "local",
                                                 ssh: .origin, readsOrigin: true, writesDestination: true)
                    routeStates[r.id] = failure.map(RunState.failed) ?? .ok
                    add(failure.map { "✘ \(r.title) · \($0.summary)" } ?? "✔ \(r.title) done", failure == nil ? .ok : .err)
                    continue
                }
                if nodes.isEmpty {
                    add("⚠ \(r.title): no nodes selected, skipped", .err)
                    routeStates[r.id] = .idle
                    continue
                }

                var source = localSource(r)
                // Staging is only needed for nodes other than the origin node itself.
                if r.sourceRemote && nodes.contains(where: { $0 != r.sourceHost }) {
                    if let failure = await pull(r, rsync) {
                        routeStates[r.id] = cancelled ? .idle : .failed(failure)
                        continue
                    }
                    source = stagedSource(r)
                }
                var firstFailure: SyncFailure?
                for id in nodes {
                    if cancelled { break }
                    states[id] = .running
                    let sameHost = r.sourceRemote && id == r.sourceHost
                    add("▶ \(id)\(sameHost ? "  [SAME NODE]" : "")\(isDry ? "  [DRY RUN]" : "")", .info)
                    let result: CommandResult
                    if sameHost {
                        result = await exec("/usr/bin/ssh", sameHostArgs(r, host: id), env: environment(for: id))
                    } else {
                        result = await exec(rsync, rsyncArgs(r, host: id, source: source), env: environment(for: id))
                    }
                    if cancelled { break }
                    if let failure = result.failure(for: r, host: id, ssh: .destination,
                                                    readsOrigin: sameHost || !r.sourceRemote, writesDestination: true) {
                        failedNodes[id] = failure
                        firstFailure = firstFailure ?? failure
                        add("✘ \(r.title) · \(failure.summary)", .err)
                    } else {
                        add("✔ \(id) done", .ok)
                    }
                    states[id] = failedNodes[id].map(RunState.failed) ?? .ok
                }
                routeStates[r.id] = cancelled ? .idle : (firstFailure.map(RunState.failed) ?? .ok)
            }
            // Anything still pending (aborted or skipped) goes back to idle.
            for id in allTargets where states[id] == .queued || states[id] == .running { states[id] = .idle }
            for r in routes where routeStates[r.id] == .queued || routeStates[r.id] == .running { routeStates[r.id] = .idle }
            add(cancelled ? "■ aborted" : "■ finished", .info)
        }
    }

    /// Remote origin: mirror it into a local staging dir once, then push from there to every node.
    private func pull(_ r: Route, _ rsync: String) async -> SyncFailure? {
        do {
            try FileManager.default.createDirectory(atPath: stageDir(r), withIntermediateDirectories: true)
        } catch {
            let failure = SyncFailure(reason: "Cannot create local staging folder: \(error.localizedDescription)")
            add(failure.summary, .err)
            return failure
        }
        add("⇣ PULL \(r.sourceHost):\(r.source.trimmed) → local staging (always real, even in dry run)", .info)
        let result = await exec(rsync, pullArgs(r), env: environment(for: r.sourceHost))
        let failure = result.failure(for: r, host: r.sourceHost, ssh: .origin, readsOrigin: true, writesDestination: false)
        if let failure, !cancelled { add("✘ \(r.title) · \(failure.summary)", .err) }
        return failure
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
        let code = await exec("/usr/bin/ssh", args, env: environment(for: host), stdin: Data((key + "\n").utf8)).code
        add(code == 0 ? "✔ key installed on \(host)" : "✘ key install failed (exit \(code))", code == 0 ? .ok : .err)
        return code == 0
    }

    // MARK: Process plumbing

    private func exec(_ exe: String, _ args: [String], env: [String: String], stdin: Data? = nil) async -> CommandResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = env
        let out = Pipe()
        let err = Pipe()
        let inPipe = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe
        do {
            try p.run()
        } catch {
            let detail = "Cannot launch \(exe): \(error.localizedDescription)"
            add(detail, .err)
            return CommandResult(code: -1, diagnostic: detail)
        }
        current = p
        defer { if current === p { current = nil } }
        async let output = drain(out, kind: .out)
        async let diagnostic = drain(err, kind: .err)
        if let stdin {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        let code = await Task.detached {
            p.waitUntilExit()
            return p.terminationStatus
        }.value
        _ = await output
        return await CommandResult(code: code, diagnostic: diagnostic)
    }

    private func drain(_ pipe: Pipe, kind: LogLine.Kind) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let splitter = LineSplitter()
                var diagnostic: String?
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    let lines = data.isEmpty ? [splitter.flush()].compactMap { $0 } : splitter.feed(data)
                    if !lines.isEmpty {
                        if kind == .err && diagnostic == nil {
                            diagnostic = lines.first { !$0.trimmed.isEmpty && !$0.hasPrefix("Warning:") }
                        }
                        DispatchQueue.main.sync { lines.forEach { self.add($0, kind) } }
                    }
                    if data.isEmpty { break }
                }
                continuation.resume(returning: diagnostic)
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
