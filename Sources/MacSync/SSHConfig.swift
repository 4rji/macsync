import Foundation

/// Minimal ~/.ssh/config reader: concrete Host aliases (no wildcards), HostName, User, Include.
enum SSHConfig {
    static func load() -> [SSHHost] {
        let base = NSHomeDirectory() + "/.ssh"
        var hosts: [SSHHost] = []
        var index: [String: Int] = [:]
        var visited = Set<String>()
        parse(base + "/config", base: base, hosts: &hosts, index: &index, visited: &visited, depth: 0)
        return hosts
    }

    private static func parse(_ path: String, base: String, hosts: inout [SSHHost],
                              index: inout [String: Int], visited: inout Set<String>, depth: Int) {
        guard depth < 5, visited.insert(path).inserted,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        var current: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let sep = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { continue }
            let key = line[..<sep].lowercased()
            let value = line[line.index(after: sep)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t=\""))
            switch key {
            case "include":
                for pattern in value.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    for file in expand(String(pattern), base: base) {
                        parse(file, base: base, hosts: &hosts, index: &index, visited: &visited, depth: depth + 1)
                    }
                }
            case "host":
                current = []
                for token in value.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    let name = String(token)
                    if name.contains(where: { "*?!:".contains($0) }) || name.hasPrefix("-") { continue }
                    if index[name] == nil {
                        index[name] = hosts.count
                        hosts.append(SSHHost(id: name))
                    }
                    current.append(name)
                }
            case "match":
                current = []
            case "hostname":
                for name in current {
                    if let i = index[name], hosts[i].hostName.isEmpty { hosts[i].hostName = value }
                }
            case "user":
                for name in current {
                    if let i = index[name], hosts[i].user.isEmpty { hosts[i].user = value }
                }
            default:
                break
            }
        }
    }

    private static func expand(_ pattern: String, base: String) -> [String] {
        var p = pattern.hasPrefix("~") ? NSHomeDirectory() + pattern.dropFirst() : pattern
        if !p.hasPrefix("/") { p = base + "/" + p }
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(p, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}
