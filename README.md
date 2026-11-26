![MacSync dashboard](dashboard.png)

# MacSync

MacSync is a macOS app for syncing files and folders over SSH with `rsync`. It loads host aliases from `~/.ssh/config` and lets you save routes between a Mac and one or more remote hosts.

- Push a local file or folder to multiple SSH hosts.
- Pull files from a remote host to a local folder.
- Copy files between remote hosts by staging them on your Mac.
- Check SSH reachability and review transfer progress and errors in the console.
- Use your existing SSH keys or save a host password or key passphrase in the macOS login Keychain.

## Node status

MacSync checks whether it can reach each node's configured SSH port without attempting a login. The route picker shows reachable nodes in green and unreachable nodes in red. The **Nodes** tab also shows which hosts use an SSH proxy and skips direct checks for those hosts.

![MacSync route picker showing online and offline nodes](status.png)

## Install from source

You need macOS 13 or later, a Swift 5.9 or newer toolchain with a macOS SDK, and `rsync` on your Mac and each remote host. Use Xcode or a compatible Command Line Tools installation to build the app.

```sh
git clone https://github.com/4rji/macsync.git
cd macsync
./build_app.sh
open build/MacSync.app
```

The script builds and ad hoc signs `build/MacSync.app`. To keep it in your Applications folder, drag it there from Finder.

## Run your first sync

1. Add the hosts you want to use to `~/.ssh/config` and open MacSync. The **Nodes** tab lists the host aliases and their reachability.
2. In **Routes**, create a route and set its source, destination path, and destination hosts or local folder.
3. Select the route, enable **Dry Run**, and click **Sync Selected** to preview changes at the destination. For remote-to-remote routes, MacSync still downloads the source into local staging during a dry run.
4. Review the console, turn off **Dry Run**, and click **Sync Selected** again. Enable **--DELETE** only when you want to remove destination files that are absent from the source.
