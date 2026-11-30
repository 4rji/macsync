import Foundation

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }
}

struct SSHHost: Identifiable, Hashable {
    let id: String          // Host alias in ~/.ssh/config
    var hostName = ""
    var user = ""

    var detail: String {
        let target = hostName.isEmpty ? id : hostName
        return user.isEmpty ? target : "\(user)@\(target)"
    }
}

enum Reach: Equatable {
    case unknown, checking, online(Int), offline, proxied
}

struct Route: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var source = ""
    var sourceRemote = false
    var sourceHost = ""
    var destination = ""      // path on every target node
    var destNodes: [String] = []   // target nodes for this route; empty = nodes checked in the NODES tab
    var destLocal = false     // copy into a local folder instead of pushing to nodes
    var localPath = ""

    var title: String { name.isEmpty ? "unnamed route" : name }
    var toLocal: Bool { destLocal }

    enum CodingKeys: String, CodingKey {
        case id, name, source, sourceRemote, sourceHost, destination, destNodes, localPath
        case destLocal = "localDestination"
    }
    // v1 stored `destLocal`, which only applied to remote origins.
    private enum LegacyKeys: String, CodingKey { case destLocal }

    init(name: String = "") { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        sourceRemote = try c.decodeIfPresent(Bool.self, forKey: .sourceRemote) ?? false
        sourceHost = try c.decodeIfPresent(String.self, forKey: .sourceHost) ?? ""
        destination = try c.decodeIfPresent(String.self, forKey: .destination) ?? ""
        destNodes = try c.decodeIfPresent([String].self, forKey: .destNodes) ?? []
        if let local = try c.decodeIfPresent(Bool.self, forKey: .destLocal) {
            destLocal = local
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let old = try legacy.decodeIfPresent(Bool.self, forKey: .destLocal) ?? false
            destLocal = sourceRemote && old
        }
        localPath = try c.decodeIfPresent(String.self, forKey: .localPath) ?? ""
    }
}

struct Settings: Codable {
    var routes: [Route] = [Route(name: "ROUTE 1")]
    var selectedRoutes: Set<UUID> = []
    var selectedNodes: Set<String> = []
    var dryRun = false
    var deleteExtra = false
    var compress = true

    enum CodingKeys: String, CodingKey { case routes, selectedRoutes, selectedNodes, dryRun, deleteExtra, compress }
    private enum Legacy: String, CodingKey { case selected, source, destination, sourceRemote, sourceHost }

    init() { selectedRoutes = Set(routes.map(\.id)) }

    // Tolerant decoding; migrates the v1 single-route settings into one Route.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: Legacy.self)
        if let r = try c.decodeIfPresent([Route].self, forKey: .routes) {
            routes = r
        } else {
            var legacy = Route(name: "ROUTE 1")
            legacy.source = try old.decodeIfPresent(String.self, forKey: .source) ?? ""
            legacy.destination = try old.decodeIfPresent(String.self, forKey: .destination) ?? ""
            legacy.sourceRemote = try old.decodeIfPresent(Bool.self, forKey: .sourceRemote) ?? false
            legacy.sourceHost = try old.decodeIfPresent(String.self, forKey: .sourceHost) ?? ""
            routes = [legacy]
            selectedRoutes = [legacy.id]
        }
        selectedRoutes = try c.decodeIfPresent(Set<UUID>.self, forKey: .selectedRoutes) ?? selectedRoutes
        selectedNodes = try c.decodeIfPresent(Set<String>.self, forKey: .selectedNodes)
            ?? old.decodeIfPresent(Set<String>.self, forKey: .selected) ?? []
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? dryRun
        deleteExtra = try c.decodeIfPresent(Bool.self, forKey: .deleteExtra) ?? deleteExtra
        compress = try c.decodeIfPresent(Bool.self, forKey: .compress) ?? compress
    }
}

enum RouteEndpoint: String { case origin = "Origin", destination = "Destination" }

enum EndpointStatus {
    case available(String), unknown(String), problem(String)

    var detail: String {
        switch self {
        case .available(let text), .unknown(let text), .problem(let text): return text
        }
    }
}

struct SyncFailure: Equatable {
    var endpoint: RouteEndpoint?
    let reason: String
    // A completed transfer describes the route as it was when the command ran.
    var attemptedRoute: Route?

    var summary: String { endpoint.map { "\($0.rawValue) · \(reason)" } ?? reason }
}

enum RunState: Equatable {
    case idle, queued, running, ok, failed(SyncFailure)
}

struct LogLine: Identifiable {
    enum Kind { case info, out, err, ok }
    let id = UUID()
    let text: String
    let kind: Kind
}
