# Caelestia DNS Selector

A reproducible overlay for [Caelestia Shell](https://github.com/caelestia-dots/shell)
(Quickshell) that adds a DNS provider selector to the status icons pill.

Hover the server-stack icon in the bar to open a popout with:

- Automatic (DHCP)
- Cloudflare (`1.1.1.1`, `1.0.0.1`)
- Google (`8.8.8.8`, `8.8.4.4`)
- Quad9 (`9.9.9.9`, `149.112.112.112`)
- AdGuard (`94.140.14.14`, `94.140.15.15`)
- Custom (comma-separated IPv4/IPv6 servers)

Changes are applied to the active NetworkManager connection with `nmcli` via
Caelestia's `Nmcli` service and persist across reconnects/reboots.

## Requirements

- Caelestia Shell installed (tested with `caelestia-shell-git 2.5.0.r82.g40bb89f`)
- NetworkManager (`nmcli`)
- `python3`, `tar`, and `curl` or `wget`
- `qs` / `caelestia` on `PATH` (for the optional automatic shell restart)

## Install

```bash
git clone https://github.com/larperdev/caelestia-dns-selector.git
cd caelestia-dns-selector
./install.sh
```

The script will:

1. Use the installed Caelestia package tree from
   `/etc/xdg/quickshell/caelestia` when present (the normal Caelestia
   package/AUR install). If that tree is unavailable, it downloads a clean
   upstream Caelestia Shell snapshot instead (or use `--ref` to force a
   specific upstream ref).
2. Apply this repo's changes using `scripts/apply.py` (anchored edits, not a
   full copy of upstream files, so upstream changes elsewhere are kept).
3. Install the result to `~/.config/quickshell/caelestia` (which overrides
   `/etc/xdg/quickshell/caelestia`).
4. Ensure `{ "id": "dns", "enabled": true }` exists in
   `~/.config/caelestia/shell.json` under `bar.statusIcons`, preserving your
   other settings.
5. Restart Caelestia Shell if it is running in the current Wayland session.

Use `./install.sh --no-restart` if you prefer to restart the shell yourself.

## Update

When Caelestia Shell or its package is updated:

```bash
git pull
./install.sh --update
```

If `/etc/xdg/quickshell/caelestia` exists (your package updated it), `--update`
copies that fresh packaged tree and re-applies the overlay. If that tree is
unavailable, `--update` reads the commit hash from the installed
`caelestia-shell-git` package (for example `2.5.0.r82.g40bb89f` → `40bb89f`),
resolves it to the full commit, downloads that exact upstream snapshot, and
re-applies the overlay; failing that it falls back to upstream `main`.

Other ways to choose an upstream version:

```bash
./install.sh --ref v2.6.0      # tag
./install.sh --ref main        # branch (same as --latest)
./install.sh --ref <commit>    # specific commit
```

### Version matching

Using the installed package tree by default (and with `--update`) keeps the
overlay's QML aligned with the compiled Caelestia Qt/QML plugins installed by
the package. Using `--latest`/`--ref main` pulls the newest upstream QML,
which may expect newer compiled plugins than the ones currently installed.

## Uninstall

```bash
./install.sh --uninstall
```

This removes the managed overlay directory and the `dns` entry from
`~/.config/caelestia/shell.json`. Your other Caelestia settings are left
untouched.

## Options

```text
--update        Rebuild from the installed Caelestia package tree
                (fallback: matching package commit, then upstream main)
--latest        Shorthand for --ref main
--ref REF       Build from an upstream branch, tag, or commit instead of the
                local package tree
                (default when no package tree exists: pinned commit for
                caelestia-shell-git 2.5.0.r82.g40bb89f)
--restart       Restart the running Caelestia Shell after applying
--no-restart    Do not restart the shell
--uninstall     Remove the managed overlay and dns status icon entry
--force         Replace/remove an existing unmanaged
                ~/.config/quickshell/caelestia directory
-h, --help      Show help
```

## What gets changed

`scripts/apply.py tree` patches a clean upstream tree in these places:

| File | Change |
| --- | --- |
| `modules/bar/popouts/Dns.qml` | New popout (copied from `src/Dns.qml`) |
| `modules/bar/components/StatusIcons.qml` | Adds a `dns` `DelegateChoice` before `bluetooth` |
| `modules/bar/popouts/Content.qml` | Registers the `dns` `Popout` before `bluetooth` |
| `modules/bar/popouts/Wrapper.qml` | Enables keyboard focus for the `dns` popout's custom text field |

`scripts/apply.py config` edits `~/.config/caelestia/shell.json` idempotently.

| Path | Purpose |
| --- | --- |
| `~/.config/quickshell/caelestia/` | Managed overlay (contains `.dns-selector` marker) |
| `~/.config/caelestia/shell.json` | User config; only `bar.statusIcons` is adjusted |
| `~/.local/state/caelestia-dns-selector/state.json` | Last installed source/upstream ref/origin |
| `~/.local/state/caelestia-dns-selector/backups/` | Last 3 backups of the overlay and `shell.json` |

The installed package tree path can be overridden with `CAELESTIA_SYSTEM_TREE`
(default `/etc/xdg/quickshell/caelestia`).

If `apply.py` cannot find an anchor because upstream refactored the bar files,
the install aborts before touching the live shell. Update the anchors in
`scripts/apply.py` for the new upstream layout, test, and push.

## Notes / caveats

- The overlay directory is managed by this repo. Don't keep unrelated manual
  edits in `~/.config/quickshell/caelestia`; they will be replaced on update.
  Put them in a separate overlay/repo and sync them, or merge them into this
  project.
- `~/.config/quickshell/caelestia` shadows `/etc/xdg/quickshell/caelestia`, so
  package updates do not automatically update the running shell config until
  you run `./install.sh --update`.
- The DNS selector operates on the active wired/Wi-Fi NetworkManager
  connection. For connections with manually assigned IP addresses it preserves
  the address/gateway; typical DHCP connections switch between DHCP DNS and a
  manual DNS override (`ipv4.ignore-auto-dns=yes`).
