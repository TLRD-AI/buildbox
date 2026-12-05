# Migrating an Existing Buildbox Machine to the Declarative Layout

This branch replaces every imperative setup step that had a declarative equivalent.
Machines set up from the previous layout need these one-time steps. Nothing below
deletes data; each step can be undone.

## What moved where

| Before | Now |
| :--- | :--- |
| `sudo bash host/apply_host_tuning.sh --apply / --rollback` | `nix build .#host-switch && sudo ./result/bin/buildbox-host-switch [--dry-run \| --rollback]` (options in `nix/modules/host`) |
| `host/etc/{sysctl.d,udev,systemd/*.conf.d}` files | Generated from `buildbox.host.*` options |
| `bash host/apply_host_tuning.sh --user-desktop` (symlinks) | `home-manager switch --flake .#<user>@<host>` |
| `host/bashrc.d/99-buildbox-env.sh` | Home Manager writes `~/.bashrc.d/99-buildbox-env.sh` |
| `host/tmux/tmux.conf`, `host/bin/ai-session` | `programs.tmux` + `pkgs.ai-session` (workstation profile) |
| Podman Quadlets `filebrowser` / `newt` / `pangolin.network` | Home Manager services `filebrowser-quantum` / `pangolin-newt` (same on Fedora and macOS) |
| `nix/pkgs/fosrl-newt.nix` (downloaded release binary) | `pkgs.fosrl-newt` from nixpkgs (built from source) |
| `homeConfigurations."bmw@Benjamins-Mac-mini"`, `"ci@macmini-ci"` | Both users live inside `darwinConfigurations.mac-mini` |
| plan 5 heredocs (`ci-build-lock`, `ci-xcode-exec`, `ci-ctl`, `ci-janitor.sh`, janitor plist, runner `.env`) | `nix/pkgs/ci-tools` + `nix/modules/home/ci-runner.nix` |
| `nix profile add nixpkgs#direnv ...` (as `ci`) | Home Manager `programs.direnv` |
| `nixos-unstable`, `LnL7/nix-darwin`, `flake-utils` | `nixpkgs-26.11`, `nix-darwin/nix-darwin` `26.11`, `home-manager` `release-26.11`, no flake-utils |
| Usernames / hostnames scattered through `flake.nix` | `nix/inventory.nix` only |

## Fedora workstation

1. **Stop and remove the Quadlets** (they would fight the new services for port 8080
   and run a second Newt with the same credentials):
   ```bash
   systemctl --user stop newt.service filebrowser.service pangolin-network.service
   rm ~/.config/containers/systemd/{newt.container,filebrowser.container,pangolin.network}
   systemctl --user daemon-reload
   ```
   Keep `~/.config/pangolin/newt.env`; the new service reads the same file.
   FileBrowser's database moves from `~/.local/share/filebrowser/data` (same path,
   so users and API tokens carry over).
2. **Repoint Pangolin.** Newt now runs on the host, so in the Pangolin dashboard change the
   Private HTTP Resource target from `http://filebrowser:8080` (or `10.89.42.10:8080`) to
   `http://127.0.0.1:8080`, and the SSH TCP resource to `127.0.0.1:22`.
3. **Remove the old symlinks Home Manager will now own**, then switch:
   ```bash
   rm -f ~/.bashrc.d/99-buildbox-env.sh ~/.config/tmux/tmux.conf ~/.local/bin/ai-session
   nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite -b before-hm
   ```
   `-b before-hm` renames any other file Home Manager would overwrite instead of failing.
4. **Apply the /etc layer.** Preview first; the first run backs up files it takes over
   (for example the installer's `/etc/nix/nix.custom.conf`) as `*.buildbox-backup`, and
   `--rollback` restores them:
   ```bash
   nix build .#host-switch
   ./result/bin/buildbox-host-switch --dry-run
   sudo ./result/bin/buildbox-host-switch
   ```
   It removes the legacy `99-tlrd-*` drop-ins and records `/etc/.git` commits as before.
5. **CI user** (optional): follow [`ci-runners.md`](ci-runners.md#3-fedora-atomic).

## Mac mini

1. Stop using the standalone Home Manager configs; nix-darwin now activates both users.
   If `home-manager` was ever run standalone for `bmw` or `ci`, remove those profiles
   first so the two installs do not conflict:
   ```zsh
   nix profile list                       # as each user
   nix profile remove home-manager-path   # if present
   ```
   As `ci`, also remove the imperative tools plan 5 installed:
   `nix profile remove direnv nix-direnv gh jq` (or by index from `nix profile list`),
   and delete the hand-written `~/.zshenv` / `~/.zshrc` (Home Manager writes them).
2. nix-darwin now manages `/etc/nix/nix.custom.conf`. If activation stops with
   "Unexpected files in /etc", move the installer's copy aside and re-run:
   `sudo mv /etc/nix/nix.custom.conf /etc/nix/nix.custom.conf.before-nix-darwin`.
3. Remove what Nix now provides: `/Users/Shared/ci-tools` and any old runner directories
   under `~ci/runners/*` (stop them with `./svc.sh stop && ./svc.sh uninstall` first,
   and remove those runners in GitHub's settings).
4. Apply: `sudo darwin-rebuild switch --flake .#mac-mini`. The configuration is now named
   after the inventory, not the hostname, so always pass `--flake .#mac-mini`.
5. Declare runners and add tokens: [`ci-runners.md`](ci-runners.md#4-macos).

## In-progress branches

The Claude Desktop work (`feat/claude-desktop-nix`) touches `flake.nix`,
`scripts/verify.sh` and `host/apply_host_tuning.sh`. When rebasing it onto this layout:
put `claude-desktop` into `nix/pkgs/overlay.nix` and `packages` (Linux only), its
unfree allowance into `pkgsFor` in `flake.nix`, the `vhost_vsock` module and `kvm`
group step into `nix/modules/host` (as `files."modules-load.d/..."` and a workstation-only
option), and its desktop/MIME registration into the Home Manager `workstation` module.
Skip its update check when `CI` is set so CI does not depend on Anthropic's apt index.
