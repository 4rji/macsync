import AppKit

// ssh re-invokes this binary as SSH_ASKPASS; answer from Keychain and exit before any UI starts.
if let host = ProcessInfo.processInfo.environment["MACSYNC_ASKPASS_HOST"] {
    guard let secret = Keychain.get(host) else { exit(1) }
    print(secret)
    exit(0)
}

MacSyncApp.main()
