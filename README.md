# Buildbox

**Buildbox turns a couple of ordinary computers into reproducible, self-hosted CI/CD and development machines, described entirely by one Nix flake.**

It is a working template, not a framework. The repository contains the complete, real configuration for two machines:

- a **Linux workstation** running Fedora Atomic (Kinoite), an immutable desktop OS, which doubles as a self-hosted GitHub Actions runner, and
- an **Apple Silicon Mac mini** that builds and tests iOS and macOS apps with Xcode as a self-hosted runner,

plus a devcontainer and a GitHub Actions pipeline that use the same pinned toolchain. Fork it, edit one inventory file with your own usernames, hostnames and runners, and you get the same setup on your own hardware.

---

## Why it exists

Machines you build software on tend to become *snowflakes*. Over months they collect hand-edited files in `/etc`, packages installed "just this once", toolchains that differ from the ones CI uses, and runner setup that only exists in someone's shell history. When a machine dies, or a second one is needed, nobody can say exactly how the first one was configured, and "works on my machine" bugs creep in between laptops, build boxes and CI.

Hosted CI does not solve this for everyone. Apple builds need a real Mac with Xcode. GPU work, private repositories and long builds are often cheaper and faster on hardware you already own. But self-hosting brings the snowflake problem back, along with security questions about running CI jobs next to your own files.

Buildbox is an answer to both: keep the hardware you have, and make every part of its setup declarative, versioned and checked.

## What it aims for

- **One source of truth.** Every package, setting, user service and CI runner on every machine comes from this flake. Who and where (usernames, hostnames, runners) live in a single file, [`nix/inventory.nix`](nix/inventory.nix).
- **Reproducible and rebuildable.** Everything is pinned by `flake.lock`. A replacement machine is a fresh OS install, Nix, and a handful of commands.
- **An untouched base OS.** The Fedora host never layers RPMs and never has `/etc` edited by hand. The Mac keeps the stock macOS. The OS can update and roll back on its own schedule.
- **The same toolchain everywhere.** The host shell, the devcontainer, the self-hosted runners and GitHub's hosted runners all use the same pinned compilers and runtimes, so a build that passes in one passes in the others.
- **Safe self-hosted CI.** Jobs run as a dedicated non-admin `ci` account (or with cgroup limits, so CI always loses to the desktop), runner tokens never enter the repository or the Nix store, and the workflow templates follow GitHub's self-hosted safety rules.
- **Every change is reviewable and reversible.** Changes go through pull requests and `nix flake check` in CI, which builds the real machine configurations. On Fedora, every `/etc` change is previewed, recorded in `/etc/.git`, and can be rolled back.
- **Public template, private state.** This repository is public and holds no secrets. Anything machine-specific or sensitive stays in a separate private repository.

## What you can do with it

| You want to... | Buildbox gives you... | Start here |
| :--- | :--- | :--- |
| Set up a Fedora Atomic machine for development without layering packages | Determinate Nix on a `composefs` host, a declarative `/etc` layer with dry-run, apply and rollback, and a Home Manager profile for your user | [Host README](host/README.md), [plan 1](docs/plans/plan-1-determinate-nix-installer.md) |
| Run GitHub Actions on your own Linux box | A rootless `systemd --user` runner, declared in the inventory, with cgroup limits and a weekly janitor | [CI runners](docs/ci-runners.md) |
| Run iOS / macOS builds on a Mac mini | nix-darwin for the whole Mac: a non-admin `ci` user, runners as LaunchAgents, a build lock, power and update policy, and Xcode helpers | [CI runners](docs/ci-runners.md), [plan 5](docs/plans/plan-5-macos-ci-xcode.md) |
| Get the same dev environment on Linux, macOS and CI | A pinned `nix develop` shell (Python and uv, Node, Flutter, native libraries, a GPU-aware headless Chromium) that `direnv` loads when you `cd` in | [Quickstart](#quickstart) |
| Onboard someone without installing anything on their host | A devcontainer built from the same `flake.lock`, with Postgres and Redis, for Podman, Docker Desktop, OrbStack or Codespaces | [Devcontainer README](.devcontainer/README.md) |
| Run long AI agent sessions and check on them from your phone | `ai-session` (tmux plus `systemd-run --user`), FileBrowser Quantum for outputs over web and WebDAV, and a Pangolin Newt tunnel with no open ports | [Mobile AI workflow](docs/mobile-ai-workflow.md) |
| Run the Claude Desktop app on an immutable Linux host | Anthropic's official `.deb`, pinned and wrapped with Nix, installed by Home Manager | [Plan 6](docs/plans/plan-6-claude-desktop.md) |
| Keep secrets and host dumps out of a public repo | A pre-commit and CI scanner, plus a two-repository pattern for private machine state | [Private overlay guide](docs/private-overlay-guide.md) |

### What it is not

- **Not a NixOS distribution.** Buildbox manages Fedora Atomic and macOS from the outside, with Nix, Home Manager and nix-darwin. It does not replace the OS.
- **Not a general-purpose CI platform.** It sets up a few self-hosted runners on machines you own. Untrusted code, such as pull requests from forks, belongs on GitHub's hosted runners.
- **Not a library with a stable API.** It is a template: you copy it and make it yours. The flake does export its modules (`homeModules.default`, `darwinModules.default`, `lib.mkHome`, `lib.mkDarwin`) if you prefer to import them.

---

## How it fits together

```text
                   flake.nix + flake.lock  (pinned nixpkgs, Home Manager, nix-darwin)
                                  |
                          nix/inventory.nix  (users, hostnames, workload, runners)
                                  |
        +-------------------------+--------------------------+-------------------------+
        |                         |                          |                         |
  Fedora Atomic host        Apple Silicon Mac          Devcontainer              GitHub Actions CI
  - /etc layer:             - nix-darwin system         - Debian + Nix,           - `nix flake check` on
    buildbox-host-switch      policy                      same flake.lock           Linux and macOS builds
  - Home Manager per user:  - Home Manager for the      - Postgres + Redis          every machine config
    workstation / ci-runner   admin and `ci` users      - Podman, Docker,         - weekly flake.lock
  - GitHub runner as a      - GitHub runners as           OrbStack, Codespaces      update PRs
    systemd user service      LaunchAgents
        |                         |
        +----- same `nix develop` shell: Python/uv, Node, Flutter, Chromium -----+
```

Each user account picks a **profile** in Home Manager:

- **`workstation`**: interactive dev tools, tmux and `ai-session`, the phone control plane (FileBrowser and Newt), desktop tweaks, and optionally Claude Desktop.
- **`ci-runner`**: a minimal environment with the self-hosted runners, CI helpers (`ci-build-lock`, `ci-xcode-exec`, `ci-ctl`, `ci-janitor`) and a weekly cleanup.

The two never share a configuration, so a CI account cannot inherit workstation services, and a workstation does not run runners unless the inventory says so.

For the reasoning behind each layer, read the [architecture overview](docs/architecture-overview.md), then the [detailed architecture](docs/architecture-detailed.md).

---

## Make it yours

1. **Fork or copy** this repository.
2. **Edit [`nix/inventory.nix`](nix/inventory.nix).** Set the usernames, hostnames, `workload` (`desktop` or `build`), optional features such as `claudeDesktop` or `logitech` (Solaar), and your runners. The flake generates every machine output from this file, so nothing else needs renaming.
3. **Check it builds:** `nix flake check -L` builds the real machine configurations for your system, the same check CI runs.
4. **Apply it** to each machine with the commands in the [quickstart](#quickstart).
5. **Add runner tokens** on each machine (never in the repository), as described in [CI runners](docs/ci-runners.md).
6. **Keep private state private.** Put host snapshots, `.env` files and internal notes in a separate private repository; see the [private overlay guide](docs/private-overlay-guide.md).

You only need the parts you use: a Mac-only or Fedora-only setup, or just the dev shell and devcontainer, all work on their own.

---

## Quickstart

### Prerequisites

[Determinate Nix](https://docs.determinate.systems/) on each machine. On Fedora Atomic with `composefs` enabled (the default on recent Kinoite releases), follow [plan 1](docs/plans/plan-1-determinate-nix-installer.md) first, because the root filesystem needs a small bootstrap before Nix can install.

### 1. Turn on the secret guardrails (any clone)

```bash
git config core.hooksPath scripts/git-hooks
```

### 2. Use the dev shell (Linux or Apple Silicon macOS)

```bash
nix develop -c bash scripts/verify.sh   # toolchain, native libraries, Chromium, secrets, shellcheck
nix flake check -L                      # build every check CI builds for this system
direnv allow                            # or: load the shell automatically when you cd in
```

### 3. Apply a machine configuration

Moving a machine from the older script-based layout? Read [`docs/migration-declarative.md`](docs/migration-declarative.md) first.

**Fedora Atomic**

```bash
# System /etc layer: preview, then apply (snapshots go to /etc/.git; --rollback removes the managed files and restores backups)
nix build .#host-switch
./result/bin/buildbox-host-switch --dry-run
sudo ./result/bin/buildbox-host-switch

# Your user (workstation profile); the user@host name comes from nix/inventory.nix
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite

# Read-only report of what is live on the host
bash host/apply_host_tuning.sh --status
```

**macOS**

```zsh
# First time, before darwin-rebuild is installed:
sudo nix run nix-darwin/nix-darwin-26.11#darwin-rebuild -- switch --flake .#mac-mini
# After that: the system plus both users (admin workstation and non-admin ci)
sudo darwin-rebuild switch --flake .#mac-mini
```

Creating the `ci` account and registering runners: [`docs/ci-runners.md`](docs/ci-runners.md).

### 4. Start the devcontainer

Works with **rootless Podman on Fedora Atomic**, **OrbStack, Docker Desktop or Colima on macOS**, **Docker on Ubuntu**, and **GitHub Codespaces**:

```bash
systemctl --user enable --now podman.socket                 # Fedora Atomic only
nix develop -c devcontainer up --workspace-folder .          # starts db, redis and dev
nix develop -c devcontainer exec --workspace-folder . bash scripts/verify.sh
```

### 5. Manage AI sessions from your phone

The workstation profile already includes FileBrowser Quantum, Pangolin Newt, tmux and `ai-session`. Keep your user services running after logout, then follow [`docs/mobile-ai-workflow.md`](docs/mobile-ai-workflow.md) to connect the tunnel:

```bash
loginctl enable-linger "$USER"
```

---

## Repository layout

| Path | What it holds |
| :--- | :--- |
| [`flake.nix`](flake.nix), [`flake.lock`](flake.lock) | Every output: dev shells, `darwinConfigurations`, `homeConfigurations`, the Fedora `host-switch`, packages and `checks` |
| [`nix/inventory.nix`](nix/inventory.nix) | The only place usernames, hostnames, workload and self-hosted runners are declared |
| [`nix/modules/home/`](nix/modules/home) | Home Manager modules and `buildbox.profile`: dev environment, FileBrowser, Newt, `ai-session`, GitHub runners, janitor |
| [`nix/modules/darwin/`](nix/modules/darwin/default.nix), [`nix/hosts/mac-mini.nix`](nix/hosts/mac-mini.nix) | macOS CI host policy (power, Fast User Switching, updates, build lock, Nix trust) and personal Mac preferences |
| [`nix/modules/host/`](nix/modules/host/default.nix) | Fedora `/etc` layer (sysctl, zram, journald, coredump, CPU EPP, Nix daemon, CI lock, linger, TuneD, NVIDIA CDI) applied by `buildbox-host-switch` |
| [`nix/pkgs/`](nix/pkgs) | `ci-tools`, `ai-session`, Claude Desktop and the overlay |
| [`nix/devshells.nix`](nix/devshells.nix) | The `default` dev shell and the lean Darwin `apple` shell |
| [`host/`](host/README.md) | Fedora bootstrap files and the read-only `apply_host_tuning.sh --status` report |
| [`.devcontainer/`](.devcontainer/README.md) | Nix-backed devcontainer |
| [`templates/workflows/`](templates/workflows) | Copy-in workflows for the self-hosted Mac (Xcode) and Fedora runners |
| [`scripts/`](scripts) | `verify.sh`, the secret scanner and its git hook, and the Claude Desktop updater |
| [`docs/`](docs/README.md) | Architecture, runbooks and the design plans |
| [`.github/`](.github/workflows/) | `nix flake check` on Linux and macOS, a Flutter iOS smoke test, devcontainer build, weekly `flake.lock` PRs, Dependabot for pinned actions |

---

## Documentation

Start with [`docs/README.md`](docs/README.md). It groups the docs into:

- **Concepts:** the [architecture overview](docs/architecture-overview.md) and [detailed architecture](docs/architecture-detailed.md).
- **Runbooks:** [CI runners](docs/ci-runners.md), the [mobile AI workflow](docs/mobile-ai-workflow.md), the [private overlay guide](docs/private-overlay-guide.md) and the [migration guide](docs/migration-declarative.md).
- **Design plans:** seven plans that record how and why each part was built. Where a plan and the code disagree, the code and runbooks are current.

---

## Security and public/private separation

This repository is intentionally **public** and contains **no secrets or raw host dumps**:

- **Never commit** `.env`, SSH or signing keys, `*.nmconnection` Wi-Fi profiles, `machine-id`, runner tokens, or raw `ostree admin config-diff` output. `scripts/check_secrets.sh` catches the common cases (secret files, host dumps, GitHub and cloud tokens, private keys) in the pre-commit hook and in CI.
- Keep machine-specific state in a separate **private** repository with **no shared Git history** (for example `../buildbox-private`), or locally under the gitignored `.local/state/`.
- Self-hosted runners only run trusted workflows: the templates use no `pull_request` or `pull_request_target` triggers and keep release secrets behind GitHub Environments with required reviewers.

See [`docs/private-overlay-guide.md`](docs/private-overlay-guide.md) for the full pattern and how `buildbox-host-switch` routes host snapshots to the private repository automatically.
