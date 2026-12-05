# Buildbox Documentation Index

Buildbox is a public template for reproducible, self-hosted CI/CD and development machines: a Fedora Atomic workstation and an Apple Silicon Mac mini, both configured entirely from one Nix flake. If you are new, read the [top-level README](../README.md) first for what it is for and what you can do with it, then come back here.

The docs fall into three groups:

- **Concepts** explain how the pieces fit and why they were chosen.
- **Runbooks** are the current, step-by-step instructions.
- **Design plans** record how each part was designed and built. They keep the reasoning, but some of their manual steps have since been replaced by the declarative layout; where a plan and a runbook disagree, follow the runbook.

---

## Concepts

- [`architecture-overview.md`](architecture-overview.md): A short tour of the layers: immutable Fedora Atomic, Determinate Nix and the flake, the devcontainer, rootless Podman, the declarative `/etc` layer, and `/etc/.git` auditing.
- [`architecture-detailed.md`](architecture-detailed.md): The technical details behind those layers: the `composefs` transient root, `LD_LIBRARY_PATH` library isolation, avoiding Podman's `docker-compose` shim, Btrfs copy-on-write workspaces, and dual-ledger `/etc` rollback.

## Runbooks

- [`ci-runners.md`](ci-runners.md): Set up self-hosted GitHub Actions runners on Fedora and macOS for a non-admin `ci` user, declared in `nix/inventory.nix`.
- [`mobile-ai-workflow.md`](mobile-ai-workflow.md): Run AI agent sessions (`ai-session`, `tmux`, `systemd-run --user`) on the workstation and view their outputs (FileBrowser Quantum and WebDAV) from your phone over a Pangolin Newt tunnel.
- [`private-overlay-guide.md`](private-overlay-guide.md): Pair this public repository with a separate private host-state repository (`buildbox-private`) without sharing Git history or leaking secrets.
- [`migration-declarative.md`](migration-declarative.md): One-time steps to move a machine from the old imperative scripts and Quadlets to the declarative layout.

---

## Design Plans

The plans are numbered in the order the work was done. Plans 5 and 7 are now implemented declaratively; their runbook is [`ci-runners.md`](ci-runners.md).

| Plan | Document | Scope |
| :--- | :--- | :--- |
| **Plan 1** | [`plans/plan-1-determinate-nix-installer.md`](plans/plan-1-determinate-nix-installer.md) | Installing Determinate Nix (`ostree` planner) on Fedora Atomic (`composefs`) using `root.transient = true` and `nix-mkdir.service` |
| **Plan 2** | [`plans/plan-2-flake-nix.md`](plans/plan-2-flake-nix.md) | Replacing ad-hoc host binaries with a pinned cross-platform `flake.nix`, `direnv`/`nix-direnv`, GPU/SwiftShader Chromium wrapper, and CI |
| **Plan 3** | [`plans/plan-3-devcontainer.md`](plans/plan-3-devcontainer.md) | Option A Nix-backed Devcontainer with rootless Podman `keep-id`, SELinux `label:disable`, `oom_score_adj` parity, and NVIDIA CDI |
| **Plan 4** | [`plans/plan-4-macos-nix-devcontainer.md`](plans/plan-4-macos-nix-devcontainer.md) | Onboarding an 8 GB Apple Silicon macOS workstation onto Nix Flakes + Devcontainer (SIP `DYLD_*` rules, Obj-C fork safety, VM memory caps) |
| **Plan 5** | [`plans/plan-5-macos-ci-xcode.md`](plans/plan-5-macos-ci-xcode.md) | Hardening an 8 GB / 256 GB M1 Mac mini as an isolated non-admin Xcode + multi-repo CI node (`mkShellNoCC`, `ci-build-lock`, `apple-release` gates) |
| **Plan 6** | [`plans/plan-6-claude-desktop.md`](plans/plan-6-claude-desktop.md) | Running Anthropic's official Claude Desktop `.deb` on Fedora Atomic with zero layering: pinned Nix `buildFHSEnv`, host-NVIDIA GL helper, `claude://` sign-in, Cowork KVM/vsock prerequisites |
| **Plan 7** | [`plans/plan-7-fedora-ci-runner.md`](plans/plan-7-fedora-ci-runner.md) | Fedora Kinoite workstation as a rootless GitHub Actions org runner for private TLRD-AI repos: nixpkgs `github-runner`, Home Manager `systemd --user` unit, cgroup limits, janitor timer |

---

## Component READMEs

- [`../host/README.md`](../host/README.md) — Fedora bootstrap files, the declarative `/etc` layer (`buildbox-host-switch`) and the read-only status report
- [`../.devcontainer/README.md`](../.devcontainer/README.md) — Nix-backed Devcontainer stack
- [`../scripts/git-hooks/README.md`](../scripts/git-hooks/README.md) — Pre-commit secret and host-artifact guardrails
