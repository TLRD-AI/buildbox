# Host OS Layer (Fedora Atomic / Kinoite)

The Fedora host is configured in three layers, all from this flake and none of them by
layering RPMs:

| Layer | Source of truth | Applied by |
| :--- | :--- | :--- |
| **Bootstrap** (must exist before Nix does) | [`etc/ostree/prepare-root.conf`](etc/ostree/prepare-root.conf), [`etc/systemd/system/nix-mkdir.service`](etc/systemd/system/nix-mkdir.service) | Once, by hand, per [plan 1](../docs/plans/plan-1-determinate-nix-installer.md) |
| **System `/etc`** | [`nix/modules/host`](../nix/modules/host/default.nix) options | `nix build .#host-switch && sudo ./result/bin/buildbox-host-switch` |
| **Per user** (shell env, tmux, ai-session, FileBrowser, Newt, Chrome flags, CI runners) | [`nix/modules/home`](../nix/modules/home) + `buildbox.profile` | `nix run .#home-manager -- switch --flake .#<user>@<host>` |

Machine identity (usernames, hostname, workload, runners) lives only in
[`nix/inventory.nix`](../nix/inventory.nix).

---

## System `/etc` layer (`buildbox-host-switch`)

Declared in [`nix/modules/host/default.nix`](../nix/modules/host/default.nix), rendered to one
store path, and copied into `/etc`:

| Managed file | From option | Purpose |
| :--- | :--- | :--- |
| `sysctl.d/99-buildbox.conf` | `buildbox.host.sysctl` | inotify headroom, zram-tuned VM settings, autogrouping per workload |
| `systemd/zram-generator.conf.d/99-buildbox-zram.conf` | `buildbox.host.zram` | zstd zram up to `min(ram / 2, 16 GiB)` |
| `systemd/journald.conf.d/99-buildbox-journal.conf` | `buildbox.host.journald` | cap journal at 250M |
| `systemd/coredump.conf.d/99-buildbox-coredump.conf` | `buildbox.host.coredump` | cap coredumps at 256M |
| `udev/rules.d/99-amd-pstate-epp.rules` | `buildbox.host.cpu.epp` | `balance_performance` (desktop) or `performance` (build) on amd-pstate-epp |
| `tmpfiles.d/buildbox.conf` | always | `/run/buildbox-ci-lock` (1777) for `ci-build-lock` |
| `nix/nix.custom.conf` | `buildbox.host.nix` | `trusted-users` (never the CI user), automatic GC via `min-free`/`max-free` |
| `systemd/system/buildbox-nvidia-cdi.service` | `buildbox.host.nvidiaCdi` | regenerates `/etc/cdi/nvidia.yaml` at boot, so driver updates never leave rootless Podman with a stale CDI spec |

Plus runtime state with no file form: TuneD profile, live EPP, and `loginctl enable-linger`
for `buildbox.host.lingerUsers` (the CI user).

How it behaves:
- **Idempotent and minimal:** unchanged files are skipped, and only the services whose
  files changed are reloaded.
- **Removes what you remove:** a manifest in `/var/lib/buildbox/manifest` lets it delete
  files that left the config (and the legacy `99-tlrd-*` drop-ins).
- **SELinux-friendly:** files are copied and `restorecon`'d, not symlinked into `/nix/store`.
  (This is also why it is not [system-manager](https://github.com/numtide/system-manager),
  which does not support SELinux yet.)
- **Safe takeover:** a file it did not write before is backed up as `*.buildbox-backup`
  and restored by `--rollback`.
- **Audited:** `/etc/.git` commits before and after every run (etckeeper if present), and
  the raw `ostree admin config-diff` goes to `../buildbox-private/hosts/<host>/` or
  gitignored `.local/state/`, never this public repo.

```bash
nix build .#host-switch
./result/bin/buildbox-host-switch --dry-run          # show the diff, change nothing
sudo ./result/bin/buildbox-host-switch               # apply
sudo ./result/bin/buildbox-host-switch --rollback    # remove everything it manages
sudo git -C /etc log --oneline -n 10                 # audit trail
bash host/apply_host_tuning.sh --status              # read-only live report
```

For a dedicated CI box set `workload = "build";` in `nix/inventory.nix`.

> **Bootstrap files and rollback:** `prepare-root.conf` (with `root.transient = true`) and
> `nix-mkdir.service` are deliberately *not* managed by `buildbox-host-switch`, because
> Nix needs them before it can run. `--rollback` therefore leaves them in place; undo
> them with the rollback section of plan 1. `root.transient` makes `/` a writable tmpfs
> overlay, a deliberate loosening of Atomic's read-only root. Recheck on each Fedora major
> release whether the Determinate installer's `ostree` planner supports composefs
> directly, so this workaround can be dropped.

---

## Per-user layer (Home Manager)

`buildbox.profile` picks what a user gets:

| Profile | Gets |
| :--- | :--- |
| `workstation` (your user) | CLI tools, direnv/nix-direnv, `~/.bashrc.d/99-buildbox-env.sh`, tmux, `ai-session`, Chrome Flatpak flags, FileBrowser Quantum + Pangolin Newt user services |
| `ci-runner` (`ci`) | CLI tools, direnv, CI helpers, GitHub runners, weekly `ci-janitor` timer. No tunnel, no WebDAV, no desktop tweaks |

```bash
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
```

## Phone control plane (FileBrowser Quantum + Pangolin Newt)

Both run as Home Manager `systemd --user` services from nixpkgs, pinned by `flake.lock`
(the same modules the Mac uses as LaunchAgents):

```bash
loginctl enable-linger "$USER"     # keep them running after logout
install -d -m 700 ~/.config/pangolin
install -m 600 docs/newt.env.example ~/.config/pangolin/newt.env && $EDITOR ~/.config/pangolin/newt.env
systemctl --user restart pangolin-newt.service
```

1. **Pangolin Private Resource:** Newt runs on the host, so target `http://127.0.0.1:8080`
   for FileBrowser and `127.0.0.1:22` for SSH. Enable **Aliases (Override DNS)** in the
   Pangolin Android app.
2. **First-time FileBrowser setup:** read the one-time admin password from
   `journalctl --user -u filebrowser-quantum.service`, sign in at `http://127.0.0.1:8080`,
   change it, and create an API token under **Settings → API Tokens**.
3. **Android WebDAV client:** `<private-url>/dav/dev/`, your FileBrowser username, and the
   API token as the password.
4. **Secrets are hidden:** `.env*`, `.netrc`, SSH keys, `*.pem`/`*.key`/`*.p12`/`*.p8` and
   `.ssh`/`.gnupg`/`.secrets` folders are excluded from the UI, search and WebDAV listings
   (`nix/modules/home/filebrowser-quantum.nix`). Treat the share as read-write access to
   your source tree anyway.

See [`../docs/mobile-ai-workflow.md`](../docs/mobile-ai-workflow.md) for the phone-side workflow.

## Pangolin machine client at boot

Newt (above) makes this box a Pangolin **site** that others reach. The Pangolin
**client** is the other direction: it puts this box on the Pangolin network so it can
reach resources such as `fedora.internal`. With `pangolinClient = true` in
`nix/inventory.nix`, the host layer installs and enables
`buildbox-pangolin-client.service`, a root system service that runs
`pangolin up client --attach` from the Nix store at every boot.

It needs a **machine client** (Pangolin dashboard → Clients → add a machine client,
and give it access to the resources this box should reach). The `olmCredentials` that
`pangolin login` saves are a user device's: the server also wants that user's session
token for those, which a root service at boot doesn't have, so it answers 401.

Credentials stay out of git and the Nix store. Keep the machine client's in a chmod 600
file next to `newt.env`, and the switch installs a validated copy at the root-only
`/etc/pangolin/client.env` (excluded from the `/etc` git snapshot):

```bash
install -m 600 docs/pangolin-client.env.example ~/.config/pangolin/client.env
$EDITOR ~/.config/pangolin/client.env     # the machine client's ID and secret
pangolin down                             # only one client can run at a time
nix build .#host-switch && sudo ./result/bin/buildbox-host-switch
systemctl status buildbox-pangolin-client
```

Turn off auto-connect in the Pangolin desktop app too, or it will fight the service
for the `pangolin` interface. With `pangolinClient.credentialsFromUser = null` the
switch leaves `/etc/pangolin/client.env` alone and you write it by hand.

---

## Why raw host diffs stay out of the public repo

`ostree admin config-diff` lists `/etc` file names such as
`NetworkManager/system-connections/<SSID>.nmconnection`, `machine-id`, `nvme/hostnqn` and
`pki/akmods/private/*.priv`. See the sanitized [`ostree-etc-diff.example.txt`](ostree-etc-diff.example.txt)
and [`../docs/private-overlay-guide.md`](../docs/private-overlay-guide.md).
