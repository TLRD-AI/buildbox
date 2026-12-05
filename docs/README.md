# Buildbox Documentation Index

Comprehensive architecture writeups, public/private secret separation guides, and the seven phased implementation plans for this buildbox stack.

---

## Architecture & Security Guides

- [`architecture-overview.md`](architecture-overview.md) — Concise 6-layer overview of immutable Fedora Atomic, Determinate Nix, Devcontainer, `Toolbx`, rootless Podman, and `/etc/.git` auditing.
- [`architecture-detailed.md`](architecture-detailed.md) — Deep technical breakdown of `composefs` transient root, `LD_LIBRARY_PATH` library isolation, Podman `docker-compose-switch` avoidance, Btrfs CoW workspaces, and dual-ledger `/etc` rollback.
- [`private-overlay-guide.md`](private-overlay-guide.md) — How to pair this public exemplar (`TLRD-AI/buildbox`) with a separate private host-state repo (`buildbox-private`) without sharing Git history or leaking secrets.
- [`ci-runners.md`](ci-runners.md) — Self-hosted GitHub Actions runners on Fedora and macOS for a non-admin `ci` user, declared in `nix/inventory.nix`.
- [`migration-declarative.md`](migration-declarative.md) — One-time steps to move a machine from the old imperative scripts and Quadlets to the declarative layout.
- [`mobile-ai-workflow.md`](mobile-ai-workflow.md) — End-to-end guide for managing AI tasks (`ai-session` / `tmux` / `systemd-run --user`) and viewing outputs (FileBrowser Quantum + WebDAV) from your phone over a Pangolin Newt tunnel.

---

## Phased Implementation Plans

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
