# Self-Hosted CI Runners (Fedora Atomic + macOS)

Both machines run GitHub Actions jobs as a dedicated, **non-admin `ci` account** whose
whole setup is declared in this flake. Admin users keep their own workstation profile;
the two never share a Home Manager configuration.

| | Fedora Atomic | macOS (Apple Silicon) |
| :--- | :--- | :--- |
| System layer | `nix/modules/host` via `buildbox-host-switch` | `nix/modules/darwin` via `darwin-rebuild` |
| `ci` user's services | Home Manager `ci@<host>` → `systemd --user` units, kept alive by linger | Home Manager inside nix-darwin → LaunchAgents limited to the Aqua session |
| Runner binary | `pkgs.github-runner` (pinned by `flake.lock`, `--disableupdate`) | same |
| Build lock | `/run/buildbox-ci-lock/build.lock` (tmpfiles, 1777) | `/Users/Shared/ci-lock/xcode.lock` (activation, 1777) |
| Store GC | Nix daemon `min-free`/`max-free` in `/etc/nix/nix.custom.conf` | Determinate Nix's own GC |
| Weekly cleanup | `ci-janitor.timer` | `ci-janitor` LaunchAgent (Sun 04:00) |
| Nix trust | `ci` is **not** in `trusted-users` | same |

The helpers `ci-build-lock`, `ci-xcode-exec` (macOS), `ci-ctl` and `ci-janitor` are
built from [`nix/pkgs/ci-tools`](../nix/pkgs/ci-tools/default.nix), shellchecked at build
time, and are on every Buildbox user's `PATH` and every runner's `PATH`.

---

## 1. Declare the runners

Runners are data in [`nix/inventory.nix`](../nix/inventory.nix):

```nix
mac.runners.my-app = {
  url = "https://github.com/<owner>/<repo>";
  labels = [ "xcode" "m1-8gb" ];
  # ephemeral = true;   # re-register after every job (needs a PAT, see below)
};

fedora.runners.my-app = {
  url = "https://github.com/<owner>/<repo>";
  labels = [ "fedora" ];
};
```

Every option is documented in [`nix/modules/home/ci-runner.nix`](../nix/modules/home/ci-runner.nix)
(`tokenFile`, `ephemeral`, `runnerGroup`, `extraPackages`, `extraEnvironment`, ...).

## 2. Give the runner a token (the only secret, never in the repo or the store)

As the `ci` user, put either a **registration token** (Settings → Actions → Runners →
New runner; valid one hour, enough for a first registration) or a **fine-grained PAT**
with *Administration: write* on the repository into the runner's token file:

```bash
install -d -m 700 ~/.config/buildbox/runners
install -m 600 /dev/stdin ~/.config/buildbox/runners/my-app.token   # paste, then Ctrl-D
```

The service waits (and retries every five minutes) until the file exists. It registers
once, then reuses its credentials in `~/.local/share/github-runner/<name>`. Changing the
runner's declaration in the flake re-registers it automatically.

## 3. Fedora Atomic

One-time, as the admin user:

```bash
sudo useradd --create-home ci                 # accounts stay imperative on Fedora
nix build .#host-switch && sudo ./result/bin/buildbox-host-switch   # linger, lock dir, nix trust
```

Then as `ci` (use `machinectl` so the user has a real systemd session):

```bash
sudo machinectl shell ci@
cd /path/to/buildbox
nix run .#home-manager -- switch --flake .#ci@fedora-kinoite
systemctl --user status 'github-runner-*'
```

For a dedicated build machine set `workload = "build";` in the inventory and re-run
`buildbox-host-switch` (TuneD `throughput-performance`, EPP `performance`, no autogrouping).

### Several runners on one machine

A runner runs one job at a time, so a workflow with several jobs queues them one
after another. Declaring more runners with the same labels lets GitHub hand out
jobs in parallel. Set `runnerSlice` on the host in the inventory to put all of a
user's runners in one `buildbox-ci.slice`: its `MemoryHigh` / `MemoryMax` /
`CPUWeight` / `IOWeight` then cap the runners together, so three runners take no
more from the desktop than one did. Each runner keeps its own checkout under its
`workDir`, so check free disk space before you add runners.

Each new runner needs its own one-time registration token. For the TLRD-AI org
runners on the Fedora box (needs the `admin:org` scope on `gh`):

```bash
install -d -m 700 ~/.config/buildbox/runners
for n in fedora-kinoite-2 fedora-kinoite-3; do
  ( umask 077
    gh api -X POST orgs/TLRD-AI/actions/runners/registration-token --jq .token \
      > ~/.config/buildbox/runners/$n.token )
done
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
systemctl --user status buildbox-ci.slice 'github-runner-*'
```

Runners already registered are adopted as they are, as long as their `url`, `name`,
`labels`, `runnerGroup`, `ephemeral` and `replace` do not change.

## 4. macOS

One-time, as the admin user (Aqua login needs a password, which nix-darwin cannot give):

```zsh
sudo sysadminctl -addUser ci -fullName "CI Runner" -home /Users/ci -shell /bin/zsh -password -
chmod 700 "/Users/$USER"
```

Log into `ci` once with Fast User Switching so its keychain and Aqua session exist,
switch back, then apply everything (both users' Home Manager included):

```zsh
sudo darwin-rebuild switch --flake .#mac-mini
```

The runner LaunchAgents only load inside `ci`'s GUI session, so keep that session alive
(Fast User Switching is enabled declaratively). Pause runners before heavy interactive
work with `ci-ctl stop` (as `ci`), resume with `ci-ctl start`.

Xcode itself stays a manual, pinned install: `xcodes install <version> --experimental-unxip`
(`xcodes` and `aria2` are installed by nix-darwin), then `sudo xcode-select -s ...`.

## 5. Workflow templates

- [`templates/workflows/xcode-selfhosted.yml`](../templates/workflows/xcode-selfhosted.yml)
- [`templates/workflows/linux-selfhosted.yml`](../templates/workflows/linux-selfhosted.yml)

Both follow the self-hosted safety rules: no `pull_request` / `pull_request_target`
triggers, `persist-credentials: false`, and release secrets only inside a GitHub
Environment with required reviewers.
