import SwiftUI

private func nodeAlpha(_ a: SSHHost, _ b: SSHHost) -> Bool {
    a.id.localizedCaseInsensitiveCompare(b.id) == .orderedAscending
}

/// Alphabetical when query is empty; otherwise fuzzy, alias hits before detail-only hits.
func rankNodes(_ hosts: [SSHHost], query: String) -> [SSHHost] {
    let q = query.trimmed
    let sorted = hosts.sorted(by: nodeAlpha)
    if q.isEmpty { return sorted }
    let first = q.lowercased().split(separator: " ").first.map(String.init) ?? ""
    var scored: [(host: SSHHost, score: Int)] = []
    for h in sorted {
        if let s = Fuzzy.match(q, in: h.id) {
            scored.append((h, s + 1000 + (h.id.lowercased().hasPrefix(first) ? 500 : 0)))
        } else if let s = Fuzzy.match(q, in: h.id + " " + h.detail) {
            scored.append((h, s))
        }
    }
    scored.sort { $0.score != $1.score ? $0.score > $1.score : nodeAlpha($0.host, $1.host) }
    return scored.map(\.host)
}

func nodeDot(_ reach: [String: Reach], _ id: String) -> Color {
    switch reach[id] {
    case .online: return Neon.green
    case .offline: return Neon.red
    default: return Color.white.opacity(0.3)
    }
}

/// Origin-node chooser: alphabetical list with type-to-jump (fuzzy, alias matches first).
/// Type to filter, ↑/↓ to move, Return to pick, Esc to close.
struct NodePicker: View {
    @Binding var selection: String
    let hosts: [SSHHost]
    let reach: [String: Reach]

    @State private var open = false
    @State private var query = ""
    @State private var hi = 0
    @FocusState private var focused: Bool

    private var matches: [SSHHost] { rankNodes(hosts, query: query) }

    private func dot(_ id: String) -> Color { nodeDot(reach, id) }

    private func pick(_ h: SSHHost) {
        selection = h.id
        open = false
    }

    var body: some View {
        Button { open.toggle() } label: {
            Text(selection.isEmpty ? "SELECT NODE ▾" : selection + " ▾")
                .font(Neon.mono(12, .bold)).foregroundColor(Neon.magenta)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(Rectangle().stroke(Neon.magenta.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
        .onChange(of: open) { isOpen in
            if isOpen { query = ""; hi = 0 }
        }
    }

    private var list: some View {
        let m = matches
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("›").font(Neon.mono(14, .black)).foregroundColor(Neon.magenta)
                TextField("", text: $query, prompt: Text("type to jump…").foregroundColor(Neon.dim))
                    .textFieldStyle(.plain).font(Neon.mono(13)).foregroundColor(.white)
                    .focused($focused)
                    .onSubmit { if m.indices.contains(hi) { pick(m[hi]) } }
                    .onMoveCommand { dir in
                        switch dir {
                        case .down: hi = min(hi + 1, max(m.count - 1, 0))
                        case .up: hi = max(hi - 1, 0)
                        default: break
                        }
                    }
                    .onChange(of: query) { _ in hi = 0 }
                Text("\(m.count)/\(hosts.count)").font(Neon.mono(10)).foregroundColor(Neon.dim)
            }
            .padding(8)
            .overlay(Rectangle().stroke(Neon.magenta.opacity(0.7), lineWidth: 1))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(m.enumerated()), id: \.element.id) { i, h in
                            Button { pick(h) } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(dot(h.id)).frame(width: 8, height: 8)
                                    Text(h.id).font(Neon.mono(12, .bold)).foregroundColor(.white)
                                    Spacer()
                                    Text(h.detail).font(Neon.mono(10)).foregroundColor(Neon.dim).lineLimit(1)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(i == hi ? Neon.magenta.opacity(0.25) : (h.id == selection ? Neon.cyan.opacity(0.12) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(h.id)
                        }
                    }
                }
                .onChange(of: hi) { i in
                    if m.indices.contains(i) { proxy.scrollTo(m[i].id) }
                }
            }
        }
        .padding(12)
        .frame(width: 360, height: 340)
        .background(Neon.bg)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}


/// Multi-select of target nodes for one route. Empty selection = use the nodes checked in the NODES tab.
struct MultiNodePicker: View {
    @Binding var selection: [String]
    let hosts: [SSHHost]
    let reach: [String: Reach]

    @State private var open = false
    @State private var query = ""
    @State private var hi = 0
    @FocusState private var focused: Bool

    private func toggle(_ id: String) {
        if let i = selection.firstIndex(of: id) { selection.remove(at: i) } else { selection.append(id) }
    }

    private var label: String {
        let valid = selection.filter { id in hosts.contains { $0.id == id } }
        if valid.isEmpty { return "CHECKED NODES ▾" }
        return (valid.count <= 2 ? valid.joined(separator: ", ") : "\(valid.count) NODES") + " ▾"
    }

    var body: some View {
        Button { open.toggle() } label: {
            Text(label)
                .font(Neon.mono(12, .bold)).foregroundColor(Neon.magenta)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .overlay(Rectangle().stroke(Neon.magenta.opacity(0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Target nodes for this route. Empty = nodes checked in the NODES tab.")
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
        .onChange(of: open) { isOpen in
            if isOpen { query = ""; hi = 0 }
        }
    }

    private var list: some View {
        let m = rankNodes(hosts, query: query)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("›").font(Neon.mono(14, .black)).foregroundColor(Neon.magenta)
                TextField("", text: $query, prompt: Text("type to jump, Return toggles…").foregroundColor(Neon.dim))
                    .textFieldStyle(.plain).font(Neon.mono(13)).foregroundColor(.white)
                    .focused($focused)
                    .onSubmit { if m.indices.contains(hi) { toggle(m[hi].id) } }
                    .onMoveCommand { dir in
                        switch dir {
                        case .down: hi = min(hi + 1, max(m.count - 1, 0))
                        case .up: hi = max(hi - 1, 0)
                        default: break
                        }
                    }
                    .onChange(of: query) { _ in hi = 0 }
                Text("\(m.count)/\(hosts.count)").font(Neon.mono(10)).foregroundColor(Neon.dim)
            }
            .padding(8)
            .overlay(Rectangle().stroke(Neon.magenta.opacity(0.7), lineWidth: 1))

            HStack(spacing: 8) {
                Button("ADD SHOWN") { for h in m where !selection.contains(h.id) { selection.append(h.id) } }
                Button("CLEAR") { selection = [] }
                Spacer()
                Text("\(selection.count) picked").font(Neon.mono(10)).foregroundColor(Neon.dim)
            }
            .buttonStyle(NeonButtonStyle(color: Neon.magenta))
            .controlSize(.small)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(m.enumerated()), id: \.element.id) { i, h in
                            let on = selection.contains(h.id)
                            Button { toggle(h.id) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: on ? "checkmark.square.fill" : "square")
                                        .foregroundColor(on ? Neon.magenta : Neon.dim)
                                    Circle().fill(nodeDot(reach, h.id)).frame(width: 8, height: 8)
                                    Text(h.id).font(Neon.mono(12, .bold)).foregroundColor(.white)
                                    Spacer()
                                    Text(h.detail).font(Neon.mono(10)).foregroundColor(Neon.dim).lineLimit(1)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(i == hi ? Neon.magenta.opacity(0.25) : (on ? Neon.magenta.opacity(0.08) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(h.id)
                        }
                    }
                }
                .onChange(of: hi) { i in
                    if m.indices.contains(i) { proxy.scrollTo(m[i].id) }
                }
            }
            Text("Empty = use the nodes checked in the NODES tab")
                .font(Neon.mono(9)).foregroundColor(Neon.dim)
        }
        .padding(12)
        .frame(width: 380, height: 380)
        .background(Neon.bg)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}
