# Plan 7 — Fedora Kinoite Workstation as a GitHub Actions Self-Hosted Runner

**Goal:** Let the Fedora Kinoite workstation run GitHub Actions jobs for the **private TLRD-AI repositories**, with zero `rpm-ostree` layering, no root, and no secrets in the repo or `/nix/store`.

**Shape:** One org-level runner (`fedora-kinoite`) from nixpkgs' pinned `github-runner`, declared under `fedora.runners` in [`nix/inventory.nix`](../../nix/inventory.nix) with `user = "bmw"` and run by the shared runner module [`nix/modules/home/ci-runner.nix`](../../nix/modules/home/ci-runner.nix) as a rootless `systemd --user` service (`github-runner-fedora-kinoite.service`) with linger. Jobs see the user's Nix profile (so `nix develop -c ...` works) and rootless Podman as `docker`.

---

## 1. Decisions

| Topic | Choice | Why |
| :--- | :--- | :--- |
| CI system | GitHub Actions self-hosted runner | Matches existing workflows and Plan 5 |
| Scope | Org runner on `TLRD-AI`, **private repos only** | A public repo's fork PR could run arbitrary code on the workstation |
| Runner group | `Default` (GitHub Free has no custom groups) with **Allow public repositories = off** | That toggle is what keeps `buildbox` and other public repos off this machine |
| Install | `pkgs.github-runner` + Home Manager `systemd.user` unit | Follows buildbox conventions (no layering, pinned in `flake.lock`) |
| Mode | Persistent (not `--ephemeral`) | Ephemeral needs a new registration token per job; revisit with a token-minting GitHub App later |
| Self-update | Disabled (`--disableupdate`) | The store is read-only; updates come from bumping `flake.lock` |
| Labels | `self-hosted`, `Linux`, `X64` (automatic) + `kinoite`, `nix` | Select with `runs-on: [self-hosted, kinoite]` |
| Resources | `Nice=10`, `CPUWeight=50`, `IOWeight=50`, `MemoryHigh=10G`, `MemoryMax=14G` | The desktop has 31 GB RAM and was already swapping; CI should lose, not the desktop |
| Disk | Work dir `~/.cache/github-runner/_work` + daily janitor timer | `/home` was 91% full (about 8 GB free) at setup time |

### Paths

| Path | Contents |
| :--- | :--- |
| `~/.config/github-runner/registration-token` | One-time token (chmod 600). Deleted automatically after registration (a PAT is kept) |
| `~/.local/share/github-runner/` | `RUNNER_ROOT`: `.runner`, `.credentials*`, `_diag/` logs. Never commit or sync |
| `~/.cache/github-runner/_work/` | Job checkouts and `_temp`. Janitor drops checkouts idle for 14 days |

---

## 2. GitHub-Side Settings (Org Admin, Browser)

1. **Org → Settings → Actions → Runner groups → Default:** confirm **Allow public repositories** is **unchecked**.
2. **Org → Settings → Actions → General → Fork pull request workflows in private repositories:** leave **Run workflows from fork pull requests** off.
3. In each private repo that will use the runner, keep secrets in GitHub Environments with required reviewers if a job deploys or signs anything.

---

## 3. Register and Start (on the Workstation)

The registration token is short-lived (1 hour) and goes straight from `gh` into a chmod 600 file. It is never printed or pasted.

```bash
# 1. Grant gh the org-admin scope needed to mint runner tokens (browser approval)
gh auth refresh -h github.com -s admin:org

# 2. Write the one-time registration token (never echoed)
install -d -m 700 ~/.config/github-runner
( umask 077
  gh api -X POST orgs/TLRD-AI/actions/runners/registration-token --jq .token \
    > ~/.config/github-runner/registration-token )

# 3. Activate the Home Manager generation (installs, enables and starts the unit + janitor timer)
cd ~/Documents/dev/box/buildbox
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite

# 4. Linger is declared: host-switch enables it for every user that has runners
nix build .#host-switch && sudo ./result/bin/buildbox-host-switch
systemctl --user enable --now podman.socket   # for `docker` / container jobs

# 5. Optional: drop the extra scope again
gh auth refresh -h github.com -r admin:org
```

> FileBrowser and Newt now run only as Home Manager services (the Podman Quadlets were removed), so stop and remove the Quadlets first: see [`docs/migration-declarative.md`](../migration-declarative.md). If activation reports an existing file it would clobber, move that file aside and switch again.
>
> A runner registered with the earlier `github-runner.service` is adopted as is: the state and work paths are unchanged, so no new token is needed.

### Verify

```bash
systemctl --user status github-runner-fedora-kinoite.service
journalctl --user -u github-runner-fedora-kinoite.service -n 50
gh api orgs/TLRD-AI/actions/runners --jq '.runners[] | "\(.name) \(.status) \(.busy)"'   # needs admin:org
ls ~/.config/github-runner/   # registration-token should be gone
```

The runner should show **Idle** under **Org → Settings → Actions → Runners**.

---

## 4. Using It from a Private Repo

```yaml
jobs:
  test:
    runs-on: [self-hosted, kinoite]
    timeout-minutes: 60
    steps:
      - uses: actions/checkout@v4
      - name: Test inside the repo's flake devShell
        run: nix develop -c bash scripts/verify.sh
```

- Do **not** add `DeterminateSystems/nix-installer-action`: Nix is already on the host.
- Jobs run as `bmw`. Treat every private-repo workflow as code that can read `~`. Keep untrusted contributors out of these repos, or move to the isolated-user option in §6.
- `docker` and `docker compose` go to rootless Podman via `DOCKER_HOST`; container jobs (`container:` / `services:`) are Docker-specific and may need adjustments.

---

## 5. Maintenance and Rollback

- **Runner version:** GitHub refuses runners that fall too far behind the latest release. Bump nixpkgs at least monthly (`nix flake update nixpkgs`, then `home-manager switch`). Home Manager restarts the service on the new store path.
- **Disk:** `systemctl --user start ci-janitor` runs a cleanup now. Tune `workRetentionDays` and `serviceConfig` (`MemoryHigh`, `MemoryMax`, ...) on the runner in `nix/inventory.nix`.
- **Pause for heavy desktop work:** `systemctl --user stop github-runner-fedora-kinoite` (a running job is cancelled after 5 minutes).
- **Re-register** (for example after removing the runner in GitHub): stop the service, `rm -rf ~/.local/share/github-runner`, write a fresh token as in §3, start it again.
- **Remove completely:**
  ```bash
  systemctl --user stop github-runner-fedora-kinoite.service
  TOKEN=$(gh api -X POST orgs/TLRD-AI/actions/runners/remove-token --jq .token)
  RUNNER_ROOT=~/.local/share/github-runner "$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#github-runner)/bin/config.sh" remove --token "$TOKEN"
  unset TOKEN
  rm -rf ~/.local/share/github-runner ~/.cache/github-runner
  ```
  Then delete the `fedora-kinoite` entry from `fedora.runners` in `nix/inventory.nix` and switch.

---

## 6. Later Hardening Options

- **Dedicated `ci` user** (like Plan 5's Mac mini): isolates jobs from `bmw`'s SSH keys, `gh` token, and browser profile. Now a one-line change: drop `user = "bmw"` from the runner (it then runs as `ciUser`), `sudo useradd --create-home ci`, and switch `ci@fedora-kinoite`. See [`docs/ci-runners.md`](../ci-runners.md).
- **Ephemeral runners** via a GitHub App that mints registration tokens, so every job starts from a clean runner state.
- **Containerised jobs** with the runner itself inside a rootless Podman Quadlet, for stronger filesystem isolation.

---

## 7. Completion Checklist

- [ ] Default runner group has **Allow public repositories** off.
- [ ] `github-runner-fedora-kinoite.service` is active and the runner is **Idle** in org settings.
- [ ] `~/.config/github-runner/registration-token` no longer exists.
- [ ] A test workflow in one private repo runs `nix develop -c ...` on `[self-hosted, kinoite]` and passes.
- [ ] `ci-janitor.timer` is listed in `systemctl --user list-timers`.
