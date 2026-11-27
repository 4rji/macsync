import Foundation
import Network

/// "Online" = TCP connect to the node's effective SSH endpoint (resolved with `ssh -G`, so
/// HostName/Port from ~/.ssh/config apply). No auth attempt, so nothing shows up as a failed login.
/// Nodes behind ProxyJump/ProxyCommand can't be probed directly and report `.proxied`.
enum Reachability {
    static func check(alias: String) async -> Reach {
        guard !Task.isCancelled, let ep = await endpoint(for: alias), !Task.isCancelled else { return .unknown }
        if ep.proxied { return .proxied }
        return await probe(host: ep.host, port: ep.port)
    }

    private static func endpoint(for alias: String) async -> (host: String, port: UInt16, proxied: Bool)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-G", alias]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        let launchLock = NSLock()
        return await withTaskCancellationHandler {
            do {
                try launchLock.withLock {
                    try Task.checkCancellation()
                    try process.run()
                }
            } catch { return nil }
            let data = await withCheckedContinuation { cont in
                DispatchQueue.global().async {
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    cont.resume(returning: data)
                }
            }
            guard !Task.isCancelled, process.terminationStatus == 0 else { return nil }
            var host = "", port: UInt16 = 22, proxied = false
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "hostname": host = parts[1]
                case "port": port = UInt16(parts[1]) ?? 22
                case "proxyjump", "proxycommand": if parts[1] != "none" { proxied = true }
                default: break
                }
            }
            return host.isEmpty ? nil : (host, port, proxied)
        } onCancel: {
            launchLock.withLock {
                if process.isRunning { process.terminate() }
            }
        }
    }

    private static func probe(host: String, port: UInt16, timeout: TimeInterval = 2.5) async -> Reach {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .unknown }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "macsync.probe")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let start = Date()
        let results = AsyncStream<Reach>(bufferingPolicy: .bufferingOldest(1)) { continuation in
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.yield(.online(Int(Date().timeIntervalSince(start) * 1000)))
                case .failed, .waiting: continuation.yield(.offline)
                default: break
                }
            }
            timer.setEventHandler { continuation.yield(.offline) }
        }
        timer.schedule(deadline: .now() + timeout)
        timer.resume()
        defer {
            timer.cancel()
            conn.cancel()
        }
        guard !Task.isCancelled else { return .unknown }
        conn.start(queue: queue)
        // Cancelling the polling task also ends a suspended AsyncStream iteration.
        for await result in results { return result }
        return .unknown
    }
}
