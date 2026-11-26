import SwiftUI

struct CredentialsSheet: View {
    let host: SSHHost
    @EnvironmentObject var engine: SyncEngine
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var pubKeys: [String] = []
    @State private var pubKey = ""
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        ZStack {
            GridBackground()
            VStack(alignment: .leading, spacing: 14) {
                Text("ACCESS // \(host.id)").font(Neon.mono(20, .black)).foregroundColor(Neon.yellow)
                    .shadow(color: Neon.yellow.opacity(0.7), radius: 7)
                Text("Keys and options from ~/.ssh/config are used automatically. Add a password only if the node needs one; it is stored in your login Keychain.")
                    .font(Neon.mono(11)).foregroundColor(Neon.dim)

                Panel(title: "PASSWORD / KEY PASSPHRASE", color: Neon.yellow) {
                    VStack(alignment: .leading, spacing: 10) {
                        NeonField(text: $password, prompt: engine.keyed.contains(host.id) ? "•••••• stored in Keychain" : "enter secret", color: Neon.yellow, secure: true)
                        HStack {
                            Button("SAVE TO KEYCHAIN") {
                                Keychain.set(password, for: host.id)
                                password = ""
                                engine.refreshKeyed()
                                status = "SAVED"
                            }
                            .buttonStyle(NeonButtonStyle(color: Neon.yellow, filled: true))
                            .disabled(password.isEmpty)
                            Button("REMOVE") {
                                Keychain.remove(host.id)
                                engine.refreshKeyed()
                                status = "REMOVED"
                            }
                            .buttonStyle(NeonButtonStyle(color: Neon.red))
                            .disabled(!engine.keyed.contains(host.id))
                        }
                    }
                }

                Panel(title: "UPLOAD PUBLIC KEY (ssh-copy-id)", color: Neon.magenta) {
                    VStack(alignment: .leading, spacing: 10) {
                        if pubKeys.isEmpty {
                            Text("No ~/.ssh/*.pub found. Create one: ssh-keygen -t ed25519")
                                .font(Neon.mono(11)).foregroundColor(Neon.dim)
                        } else {
                            Picker("", selection: $pubKey) {
                                ForEach(pubKeys, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                            }
                            .labelsHidden().frame(maxWidth: 260)
                        }
                        Text("Needs the password saved above. Appends the key to ~/.ssh/authorized_keys on the node.")
                            .font(Neon.mono(10)).foregroundColor(Neon.dim)
                        Button("INSTALL KEY") {
                            busy = true
                            Task {
                                let ok = await engine.installKey(host: host.id, pubKeyPath: pubKey)
                                status = ok ? "KEY INSTALLED" : "FAILED — see console"
                                busy = false
                            }
                        }
                        .buttonStyle(NeonButtonStyle(color: Neon.magenta, filled: true))
                        .disabled(busy || pubKey.isEmpty || !engine.keyed.contains(host.id))
                    }
                }

                HStack {
                    Text(status).font(Neon.mono(11, .bold)).foregroundColor(Neon.green)
                    Spacer()
                    Button("CLOSE") { dismiss() }.buttonStyle(NeonButtonStyle(color: Neon.cyan))
                }
            }
            .padding(20)
        }
        .frame(width: 520, height: 520)
        .onAppear {
            let dir = NSHomeDirectory() + "/.ssh"
            pubKeys = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { $0.hasSuffix(".pub") }.sorted().map { dir + "/" + $0 }
            pubKey = pubKeys.first(where: { $0.hasSuffix("id_ed25519.pub") }) ?? pubKeys.first ?? ""
        }
    }
}
