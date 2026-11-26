import Foundation
import Network

/// "Online" = TCP connect to the node's effective SSH endpoint (resolved with `ssh -G`, so
/// HostName/Port from ~/.ssh/config apply). No auth attempt, so nothing shows up as a failed login.
/// Nodes behind ProxyJump/ProxyCommand can't be probed directly and report `.proxied`.
enum Reachability {
    static func check(alias: String) async -> Reach {
        guard let ep = await endpoint(for: alias) else { return .unknown }
        if ep.proxied { return .proxied }
        return await probe(host: ep.host, port: ep.port)
    }

    private static func endpoint(for alias: String) async -> (host: String, port: UInt16, proxied: Bool)? {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                p.arguments = ["-G", alias]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { cont.resume(returning: nil); return }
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
                cont.resume(returning: host.isEmpty ? nil : (host, port, proxied))
            }
        }
    }

    private static func probe(host: String, port: UInt16, timeout: TimeInterval = 2.5) async -> Reach {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .unknown }
        return await withCheckedContinuation { cont in
            let q = DispatchQueue(label: "macsync.probe")
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let start = Date()
            var finished = false
            func finish(_ r: Reach) {          // always runs on q
                guard !finished else { return }
                finished = true
                conn.cancel()
                cont.resume(returning: r)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.online(Int(Date().timeIntervalSince(start) * 1000)))
                case .failed, .waiting: finish(.offline)    // refused / no route
                default: break
                }
            }
            q.asyncAfter(deadline: .now() + timeout) { finish(.offline) }
            conn.start(queue: q)
        }
    }
}
