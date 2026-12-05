# Buildbox — Declarative CI/CD + Dev Machines on Determinate Nix

A reproducible, zero-snowflake template for **CI/CD and development machines**: a **Fedora Atomic / Kinoite (`rpm-ostree`)** host and an **Apple Silicon macOS (`aarch64-darwin`) runner**, both on **Determinate Nix**, plus a matching Nix-backed devcontainer and **GitHub Actions CI**. Every machine is described by one flake: nix-darwin + Home Manager on the Mac, Home Manager + a declarative `/etc` layer on Fedora, self-hosted runners as per-user services for a non-admin `ci` account, all pinned by `flake.lock` and checked in CI.

---

## Architecture at a Glance

```text
  +-------------------------------------------------------------------+
  |  Layer 1: Immutable Host OS (Fedora Atomic / Kinoite)             |
  |  * Read-only /usr (zero rpm-ostree package layering)              |
  |  * /etc/ostree/prepare-root.conf (composefs + root.transient=true)|
  |  * /etc/systemd/system/nix-mkdir.service (pre-mounts /nix)        |
  |  * nix/modules/host -> buildbox-host-switch (/etc + .git ledger)  |
  +---------------------------------+---------------------------------+
                                    |
  +---------------------------------v---------------------------------+
  |  Layer 2: Declarative Nix Flake (flake.nix + flake.lock + .envrc) |
  |  * nixpkgs-26.11 + home-manager + nix-darwin, nix/inventory.nix   |
  |  * darwinConfigurations (admin + ci users), homeConfigurations    |
  |  * Self-hosted GitHub runners as systemd user / Aqua LaunchAgents |
  |  * x86_64-linux, aarch64-linux, aarch64-darwin (mkShellNoCC)      |
  |  * Pinned Python 3.15, uv, Node 22, Flutter, Brotli, Binaryen     |
  |  * Isolated NVIDIA GL/EGL + SwiftShader Chromium wrapper on Linux |
  +---------------------------------+---------------------------------+
                                    |
  +---------------------------------v---------------------------------+
  |  Layer 3: Option A Nix-Backed Devcontainer (.devcontainer/)       |
  |  * Debian Bookworm + single-user Nix + direnv + BASH_ENV          |
  |  * init-host.sh auto-detects rootless Podman keep-id, SELinux,    |
  |    systemd app.slice oom_score_adj parity, and NVIDIA CDI         |
  |  * Postgres 16 + Redis 7 Compose stack with named /nix volume     |
  +---------------------------------+---------------------------------+
                                    |
  +---------------------------------v---------------------------------+
  |  Layer 4: Secret Guardrails & Private Host Overlay                |
  |  * scripts/check_secrets.sh + scripts/git-hooks/pre-commit        |
  |  * Raw host state (ostree-etc-diff.txt, .env) stays outside this  |
  |    public repo in ../buildbox-private or gitignored .local/state  |
  +---------------------------------+---------------------------------+
                                    |
  +---------------------------------v---------------------------------+
  |  Layer 5: Phone-Manageable AI Control & Output Plane              |
  |  * Pangolin Newt user service (outbound WireGuard, zero ports)    |
  |  * FileBrowser Quantum (Web UI + /dav/dev/ WebDAV for outputs)    |
  |  * Key-only SSH + ai-session (tmux + systemd-run --user + linger) |
  +-------------------------------------------------------------------+
```

---

## Repository Layout

| Path | Purpose |
| :--- | :--- |
| [`flake.nix`](flake.nix) & [`flake.lock`](flake.lock) | All machine outputs: devShells, `darwinConfigurations`, `homeConfigurations`, the Fedora `host-switch`, packages and `checks` |
| [`nix/inventory.nix`](nix/inventory.nix) | The only place usernames, hostnames, workload and self-hosted runners are declared |
| [`nix/modules/home/`](nix/modules/home) | Home Manager modules and `buildbox.profile` (`workstation` / `ci-runner`): dev env, FileBrowser, Newt, ai-session, GitHub runners, janitor |
| [`nix/modules/darwin/`](nix/modules/darwin/default.nix) & [`nix/hosts/mac-mini.nix`](nix/hosts/mac-mini.nix) | macOS CI host policy (power, Fast User Switching, updates, build lock, Nix trust) and personal Mac taste |
| [`nix/modules/host/`](nix/modules/host/default.nix) | Fedora `/etc` layer (sysctl, zram, journald, coredump, EPP, Nix daemon, CI lock, linger, TuneD, NVIDIA CDI) applied by `buildbox-host-switch` |
| [`nix/pkgs/`](nix/pkgs) | `ci-tools` (`ci-build-lock`, `ci-xcode-exec`, `ci-ctl`, `ci-janitor`), `ai-session`, overlay |
| [`nix/devshells.nix`](nix/devshells.nix) | `default` devShell (Python 3.15/uv wrapped with native libs, Node 22, Flutter, Chromium wrapper) and the lean Darwin `apple` shell |
| [`.envrc`](.envrc) & [`.env.example`](.env.example) | `direnv` + `nix-direnv` activation and zero-secret local env template |
| [`.devcontainer/`](.devcontainer/README.md) | Nix-backed devcontainer (pinned Nix, flake-locked direnv, versioned `/nix` volume) |
| [`host/`](host/README.md) | Fedora bootstrap files (`prepare-root.conf`, `nix-mkdir.service`) and the read-only `apply_host_tuning.sh --status` report |
| [`nix/pkgs/claude-desktop/`](nix/pkgs/claude-desktop/default.nix) & [`scripts/update-claude-desktop.sh`](scripts/update-claude-desktop.sh) | Anthropic's official Claude Desktop `.deb` in a pinned `buildFHSEnv`, installed by Home Manager when `claudeDesktop = true` in the inventory; see [plan 6](docs/plans/plan-6-claude-desktop.md) |
| [`templates/workflows/`](templates/workflows) | Copy-in workflows for the self-hosted Mac (Xcode) and Fedora runners |
| [`scripts/verify.sh`](scripts/verify.sh) | Secrets hygiene, `shellcheck`, Nix toolchain & native C libraries, Compose config, devcontainer Nix pin, headless Chromium |
| [`scripts/check_secrets.sh`](scripts/check_secrets.sh) & [`scripts/git-hooks/`](scripts/git-hooks/README.md) | Secret and host-artifact scanner run by `pre-commit` and CI |
| [`docs/`](docs/README.md) | Architecture, [CI runners](docs/ci-runners.md), [migration from the imperative layout](docs/migration-declarative.md), and phased plans |
| [`.github/`](.github/workflows/) | `nix flake check` on Linux + macOS (builds the real machine configs), Flutter iOS smoke test, devcontainer build, weekly `flake.lock` PRs, Dependabot for SHA-pinned actions |

---

## Quickstart

### 1. Enable Pre-Commit Secret Guardrails (Recommended on Any Clone)

```bash
git config core.hooksPath scripts/git-hooks
```

### 2. Enter the Declarative Nix DevShell (Linux or Apple Silicon macOS)

Requires [Determinate Nix](https://docs.determinate.systems/) (on Fedora Atomic 41+/45+ with `composefs`, follow [`docs/plans/plan-1-determinate-nix-installer.md`](docs/plans/plan-1-determinate-nix-installer.md) first):

```bash
# Run full verification inside the pinned devShell
nix develop -c bash scripts/verify.sh

# Build every check CI builds for this system (devShells, machine configs, tools)
nix flake check -L

# Or auto-load the shell when entering this directory
direnv allow
```

### 3. Apply a Machine Configuration

Identities and runners live in [`nix/inventory.nix`](nix/inventory.nix). Moving an existing machine from the old scripts? Read [`docs/migration-declarative.md`](docs/migration-declarative.md) first.

```bash
# Fedora Atomic: /etc layer (preview, apply, roll back) with /etc/.git snapshots
nix build .#host-switch
./result/bin/buildbox-host-switch --dry-run
sudo ./result/bin/buildbox-host-switch
#   ...and per user (workstation profile)
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
bash host/apply_host_tuning.sh --status        # read-only live report

# macOS: system + both users (admin workstation and non-admin ci runner)
sudo darwin-rebuild switch --flake .#mac-mini
```

Self-hosted GitHub Actions runners for both machines: [`docs/ci-runners.md`](docs/ci-runners.md).

### 4. Boot the Exemplar Nix-Backed Devcontainer

Works on **Fedora Atomic rootless Podman**, **macOS (OrbStack / Docker Desktop / Colima)**, **Ubuntu**, and **GitHub Codespaces**:

```bash
# On Fedora Atomic, ensure the user Podman socket is active first:
systemctl --user enable --now podman.socket

# Start db, redis, and dev (auto-generates gitignored .env & docker-compose.local.yml)
nix develop -c devcontainer up --workspace-folder .

# Run checks inside the devcontainer
nix develop -c devcontainer exec --workspace-folder . bash scripts/verify.sh
```

### 5. Manage AI Tasks & View Outputs from Your Phone

Run AI agents persistently on your workstation and inspect Markdown reports, diffs, images, and logs from your phone over a zero-port-forwarding Pangolin tunnel:

```bash
# FileBrowser Quantum, Pangolin Newt, tmux and ai-session come with the workstation profile
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
loginctl enable-linger "$USER"
```

See [`docs/mobile-ai-workflow.md`](docs/mobile-ai-workflow.md) for the full setup (Pangolin Private HTTP + SSH TCP resources, `ai-session` / `tmux`, and WebDAV sync).

---

## Security & Public/Private Repository Separation

`TLRD-AI/buildbox` is intentionally **public** and contains **zero secrets or raw host dumps**:
- **Never commit** `.env`, SSH/signing keys, `*.nmconnection` Wi-Fi profiles, `machine-id`, or raw `ostree admin config-diff` snapshots to this repository.
- Keep machine-specific state in a separate **private** repository with **zero shared Git history** (for example `../buildbox-private`), or locally under gitignored `.local/state/`.
- See [`docs/private-overlay-guide.md`](docs/private-overlay-guide.md) for the full dual-repo pattern, why you should never fork a private secrets repo into a public one, and how `buildbox-host-switch` routes host snapshots to `../buildbox-private` automatically.
