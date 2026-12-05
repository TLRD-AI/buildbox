# Plan 5: Harden an 8 GB / 256 GB Apple M1 Mac mini as an Isolated Xcode & Multi-Repo CI Node

**Goal:** Turn an **8 GB / 256 GB Apple M1 Mac mini** (`arm64` / `aarch64-darwin`, 4P + 4E cores) into a hardened, hybrid workstation + self-hosted Apple/Xcode CI node dedicated strictly to building and testing Apple targets (**iOS → Safari → macOS**, never Linux/backend/Docker test suites)—using per-repo GitHub Actions self-hosted runners (restricted defensively as if every repo were public), Tailscale SSH for ad-hoc builds, an isolated non-admin `ci` user with its own `ci.keychain-db`, pinned `Xcode.app` + minimal iOS Simulator footprint, and clean Nix-vs-Xcode toolchain isolation.

**Prerequisites:** Plan 4 Phases 0–2 completed (Determinate Nix `aarch64-darwin` + `direnv`/`nix-direnv` installed; Linux container VMs omitted/reclaimed on a 256 GB SSD).

> **Status: implemented declaratively.** Everything in this plan that is machine state rather than a secret now lives in the flake and is applied with `sudo darwin-rebuild switch --flake .#mac-mini`: power policy, Fast User Switching, update policy, `/Users/Shared/ci-lock`, Nix `trusted-users` ([`nix/modules/darwin`](../../nix/modules/darwin/default.nix)); the `ci` user's shell, direnv, Xcode defaults, Spotlight exclusions, runners and janitor ([`ci-runner` profile](../../nix/modules/home/ci-runner.nix)); and `ci-build-lock` / `ci-xcode-exec` / `ci-ctl` / `ci-janitor` ([`nix/pkgs/ci-tools`](../../nix/pkgs/ci-tools/default.nix)). The remaining manual steps are the ones that involve a password or secret: creating the `ci` account, its keychain, Xcode installation and runner tokens. The setup runbook is [`docs/ci-runners.md`](../ci-runners.md); this plan keeps the reasoning. Tailscale was later replaced by Pangolin (see `docs/mobile-ai-workflow.md`).

---

## 1. Resource Budget (256 GB SSD / 8 GB Unified RAM)

| Component | Target Allocation | Control Mechanism |
| :--- | :--- | :--- |
| macOS OS / SSV + Recovery | ~28–35 GB | System-managed |
| Interactive admin apps & files | ~25–40 GB | Keep media/VMs off internal SSD |
| Multi-user `/nix` (`Nix Store` APFS volume) | ~6–10 GB | Weekly `nix store gc` |
| Single pinned `/Applications/Xcode.app` | ~12–16 GB | Installed via `xcodes --experimental-unxip`; `.xip` deleted immediately |
| **Single** latest arm64 iOS Simulator runtime | ~7–10 GB | Prune watchOS / tvOS / visionOS / older runtimes |
| DerivedData + SPM + CocoaPods + Runner workdirs | ~15–25 GB cap | Weekly `ci-janitor.sh` pruning |
| **Free Space Floor (APFS CoW + Swap)** | **>= 30–40 GB free** | `ci-xcode-exec` aborts cleanly if `< 25 GB` free |

### 8 GB Unified Memory Guardrails
- **Strict Build Serialization (`ci-build-lock`):** Two concurrent `xcodebuild` or `dart2wasm` jobs exhaust 8 GB RAM and trigger macOS Jetsam (`SIGKILL`). Every CI job and ad-hoc SSH build acquires `/Users/Shared/ci-lock/xcode.lock`.
- **4-Core Concurrency Cap:** Match M1's 4 Performance cores (`-jobs 4` for `xcodebuild`, `COMPILER_INDEX_STORE_ENABLE=NO`).
- **Interactive Pause/Resume:** Fast User Switching keeps `ci`'s Aqua GUI session alive; `ci-ctl stop` / `start` drains runners cleanly before heavy interactive work.

---

## 2. Defensive Topology & Security Model

```text
  GitHub (<org>/<repo-a>, <org>/<repo-b>, ...)             Linux Workstation
         |                                                         |
         |  ONLY push(main), push(v*), workflow_dispatch           |  Tailscale (tailnet)
         |  (NO pull_request / pull_request_target!)               |  ssh ci@<mac-ci-host>
         v                                                         v
+----------------------------------------------------------------------------------+
|  M1 Mac mini (8 GB RAM / 256 GB SSD) -- Hybrid Workstation + CI                  |
|                                                                                  |
|  +----------------------------------+   +--------------------------------------+ |
|  | $ADMIN_USER (Interactive Admin)  |   | ci (Dedicated Standard / Non-Admin)  | |
|  | * Personal SSH, Apple ID, IDE    |   | * Background Aqua session            | |
|  | * chmod 700 /Users/$ADMIN_USER   |   | * LaunchAgents: ~/runners/<repo>     | |
|  | * Tailscale admin + sudo access  |   | * ~/Library/Keychains/ci.keychain-db | |
|  +----------------------------------+   +-------------------+------------------+ |
|                                                             v                    |
|  Shared System Tools (nix/pkgs/ci-tools via nix-darwin + Home Manager):           |
|  * ci-build-lock -> /Users/Shared/ci-lock/xcode.lock (1 heavy build at a time)   |
|  * ci-xcode-exec -> sanitized DEVELOPER_DIR/SDKROOT/DYLD_* + 25 GB disk guard    |
+----------------------------------------------------------------------------------+
```

**Key rules:**
1. Under a **GitHub Organization**, you can share org-level runners; under a personal account, register per-repo runner directories (`~/runners/<repo>`) while `/Users/Shared/ci-lock/xcode.lock` serializes builds across all repos.
2. **Public-Repo Defense:** Self-hosted workflows **never** listen to `pull_request` or `pull_request_target`, `ci` has zero `sudo` access and cannot read `/Users/$ADMIN_USER`, `ci` is **not** in Nix `trusted-users`, and signing credentials live behind a **GitHub Environment (`apple-release`) with Required Reviewers**.

---

## 3. Phase 0 — Pre-Flight Audit & Plan 4 Container Reclaim

Run read-only checks first as `$ADMIN_USER`:

```zsh
uname -m
sysctl -n hw.memsize hw.ncpu hw.perflevel0.logicalcpu hw.perflevel1.logicalcpu
df -h /
diskutil apfs list
tmutil listlocalsnapshots /
sw_vers
xcode-select -p 2>/dev/null || echo "NO_XCODE_SELECT"
ls -d /Applications/Xcode*.app 2>/dev/null || echo "NO_XCODE_APP"
xcrun simctl list runtimes 2>/dev/null || true
pmset -g
fdesetup status
which -a nix direnv brew tailscale orb colima docker podman fastlane pod xcodes aria2
```

If Plan 4 container runtimes were tried on the 256 GB SSD, reclaim space before `.xip` extraction (which temporarily needs ~35–40 GB free):

```zsh
orb delete -f 2>/dev/null || true
colima delete -f 2>/dev/null || true
nix store gc
df -h /   # Target >= 60-80 GB free before installing Xcode
```

---

## 4. Phase 1 — Host Hardening, Power, FileVault & Tailscale SSH

Declared in [`nix/modules/darwin`](../../nix/modules/darwin/default.nix) and applied by `darwin-rebuild`: no system or disk sleep, display sleep after 10 minutes, restart after power failure, Wake-on-LAN, no Power Nap or standby, Fast User Switching (`MultipleSessionEnabled`) so `ci`'s Aqua session stays alive, and no automatic macOS or App Store updates so overnight updates never break pinned Xcode SDKs mid-build.

- **Headless Display:** Plug in a ~$8 4K HDMI dummy plug if running headless so macOS keeps a hardware framebuffer active.
- **Unsandboxed Tailscale Daemon (`tailscale up --ssh`):** Mac App Store / GUI `Tailscale.app` builds run in Apple's NetworkExtension sandbox and do not support `tailscale up --ssh` or pre-login networking. Install Homebrew's CLI daemon instead:
  ```zsh
  brew uninstall --cask tailscale-app 2>/dev/null || true
  brew install tailscale
  sudo brew services start tailscale
  sudo tailscale up --ssh --hostname=<mac-ci-host>
  tailscale status
  ```
  Restrict SSH access in Tailscale ACLs so only your admin workstation can connect to `ci@<mac-ci-host>`.
- **FileVault Tradeoff:**
  - *FileVault ON + UPS:* Use `sudo fdesetup authrestart` for planned remote reboots; accept manual unlock if AC power fails beyond UPS runtime.
  - *FileVault OFF + encrypted CI secret vault:* Only if physically secure at home and 100% unattended power recovery (`autorestart 1`) is required.

---

## 5. Phase 2 — Dedicated Non-Admin `ci` User & `ci.keychain-db`

```zsh
# Create standard (non-admin) user `ci`
sudo sysadminctl -addUser ci \
  -fullName "MacMini CI Runner" \
  -home /Users/ci \
  -shell /bin/zsh \
  -password -

id ci
groups ci | grep -vw admin && echo "NON_ADMIN_OK"

chmod 700 "/Users/$ADMIN_USER"
sudo chmod 700 /Users/ci
# /Users/Shared/ci-lock (1777) is created by nix-darwin activation.
```

Inside `ci`'s GUI/SSH session (log into `ci` once via Fast User Switching so Aqua/Keychain initialize cleanly):

```zsh
# 1. Secret directories (App Nap and Spotlight exclusions are declarative)
mkdir -p ~/.secrets ~/.appstoreconnect/private_keys
chmod 700 ~/.secrets ~/.appstoreconnect ~/.appstoreconnect/private_keys

# 2-3. Tools, direnv/nix-direnv, ~/.zshenv / ~/.zshrc, App Nap, Spotlight exclusions:
#      all declared by Home Manager for `ci` (buildbox.profile = "ci-runner").
#      Do NOT `nix profile add` them here; it conflicts with Home Manager.

# 4. Create isolated CI keychain (keep empty for unsigned PR/main CI; use ephemeral
#    per-job keychains under $RUNNER_TEMP deleted via `if: always()` for releases)
openssl rand -base64 32 > ~/.secrets/ci-keychain-pass
chmod 600 ~/.secrets/ci-keychain-pass
KEYCHAIN_PATH="$HOME/Library/Keychains/ci.keychain-db"
KC_PASS="$(cat ~/.secrets/ci-keychain-pass)"
security create-keychain -p "$KC_PASS" "$KEYCHAIN_PATH"
security set-keychain-settings -lut 3600 "$KEYCHAIN_PATH"
security unlock-keychain -p "$KC_PASS" "$KEYCHAIN_PATH"
security list-keychains -d user -s "$KEYCHAIN_PATH" "$HOME/Library/Keychains/login.keychain-db"
```

---

## 6. Phase 3 — Pinned Xcode & Minimal Simulator Runtime

Run as `$ADMIN_USER`:

```zsh
# xcodes + aria2 come from nix-darwin; fastlane, cocoapods, create-dmg from `nix develop .#apple`

xcodes list | tail -n 20
xcodes install <XCODE_VERSION> --experimental-unxip
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
sudo xcodebuild -runFirstLaunch

# Install only the arm64 iOS Simulator runtime; prune unused ones
sudo xcodebuild -downloadPlatform iOS -architectureVariant arm64
xcrun simctl runtime list
xcrun simctl delete unavailable
```

The `ci` user's headless Xcode defaults (4 concurrent compile tasks, build durations, skipped macro/plugin fingerprint validation under both spellings of Apple's key) are set by Home Manager's `targets.darwin.defaults` in the `ci-runner` profile.

---

## 7. Phase 4 — Nix vs. Xcode Toolchain Isolation & 8 GB Build Lock

Because the devShells use `pkgs.mkShellNoCC` on Darwin and unset `DEVELOPER_DIR` / `SDKROOT`, host Xcode works alongside Nix tools. The two wrappers that used to be copied into `/Users/Shared/ci-tools` are now Nix packages in [`nix/pkgs/ci-tools`](../../nix/pkgs/ci-tools/default.nix), on every Buildbox user's and runner's `PATH`:

1. **`ci-build-lock <cmd...>`**: machine-wide `flock` mutex on `/Users/Shared/ci-lock/xcode.lock` (directory created 1777 by nix-darwin), shared by the admin user's interactive builds and every runner job.
2. **`ci-xcode-exec <cmd...>`**: aborts below `CI_MIN_FREE_GB` (default 25) free, then runs the command under `ci-build-lock` and `caffeinate -s` with `SDKROOT`, `CC`/`CXX`/`LD`/`AR`, `NIX_*` and `DYLD_*` removed and `DEVELOPER_DIR` pointed at `/Applications/Xcode.app`.

---

## 8. Phase 5 — Self-Hosted Runners, Hybrid Control & Defensive CI Design

### 8.1 Runners as `ci` LaunchAgents (declarative)

Runners are declared in `nix/inventory.nix` (`mac.runners.<name> = { url; labels; ... }`) and become Home Manager LaunchAgents for `ci`, restricted to the Aqua session (`LimitLoadToSessionType = Aqua`) that keychain access, `codesign` and CoreSimulator need. The runner binary is `pkgs.github-runner` from the pinned nixpkgs (no `latest` tarball download, `--disableupdate`), registration reads a chmod-600 token file at start-up, and the LaunchAgent's `PATH` already includes Nix, the CI helpers and system tools, so no `~/runners/<repo>/.env` editing. See [`docs/ci-runners.md`](../ci-runners.md).

### 8.2 Hybrid Pause / Resume (`ci-ctl`)

`ci-ctl stop | start | status` (from `ci-tools`) boots out or bootstraps the `ci` user's runner LaunchAgents before and after heavy interactive work.

### 8.3 Generic Defensive `xcode-ci.yml` & Release Signing Pattern
- **Never** trigger `self-hosted` jobs on `pull_request` or `pull_request_target`; restrict to `push` (`main` / `v*`) and `workflow_dispatch`.
- In repository Settings -> Actions -> General -> Fork pull request workflows, require approval for outside collaborators.
- Gate signing/notarization secrets (`CERTIFICATE_P12`, `CERTIFICATE_PASSWORD`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_CONTENT`, `MATCH_PASSWORD`, `MATCH_GIT_URL`) inside GitHub Environment **`apple-release`** with **Required reviewers**:
  - **Direct macOS distribution:** Use ephemeral `$RUNNER_TEMP/build.keychain-db` (`set-keychain-settings`, `unlock-keychain`, `security import ... -T /usr/bin/codesign -T /usr/bin/xcodebuild`, `security set-key-partition-list -S apple-tool:,apple:,codesign:`), `xcodebuild archive` + `-exportArchive`, `xcrun notarytool submit ... --wait`, `xcrun stapler staple`, and delete temp keychain/`.p8` in `if: always()`.
  - **App Store / TestFlight distribution:** Use Fastlane `setup_ci(force: true)` + `app_store_connect_api_key(...)` + `match(readonly: true, ...)` + `build_app` + `upload_to_testflight`, cleaning temporary keychains/profiles in `ensure` / `if: always()`.

```yaml
name: Apple & Xcode CI

on:
  push:
    branches: [main]
    tags: ["v*"]
  workflow_dispatch:

concurrency:
  group: xcode-ci-${{ github.ref }}
  cancel-in-progress: true

permissions:
  contents: read

jobs:
  build-unsigned:
    if: ${{ github.event_name != 'pull_request' && github.event_name != 'pull_request_target' }}
    runs-on: [self-hosted, macOS, ARM64, xcode, m1-8gb]
    steps:
      - uses: actions/checkout@v4
        with:
          clean: true
          persist-credentials: false
      - name: Build iOS target (unsigned Simulator validation)
        run: |
          ci-xcode-exec xcodebuild build \
            -scheme "<IOS_SCHEME>" \
            -destination "generic/platform=iOS Simulator" \
            -derivedDataPath "$RUNNER_TEMP/DerivedData" \
            -jobs 4 -skipMacroValidation -skipPackagePluginValidation \
            COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=""
      - name: Build Safari / macOS target (unsigned)
        run: |
          ci-xcode-exec xcodebuild build \
            -scheme "<MACOS_OR_SAFARI_SCHEME>" \
            -destination "platform=macOS,arch=arm64" \
            -derivedDataPath "$RUNNER_TEMP/DerivedData" \
            -jobs 4 -skipMacroValidation -skipPackagePluginValidation \
            COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY=""

  release:
    needs: build-unsigned
    if: ${{ startsWith(github.ref, 'refs/tags/v') }}
    environment: apple-release
    runs-on: [self-hosted, macOS, ARM64, xcode, m1-8gb]
    steps:
      - uses: actions/checkout@v4
        with:
          clean: true
          persist-credentials: false
      - name: Signed archive & notarize / upload
        run: ci-xcode-exec bundle exec fastlane release
```

---

## 9. Phase 6 — Automated 256 GB Disk Hygiene (`ci-janitor.sh`)

`ci-janitor` (from `ci-tools`) runs weekly (Sunday 04:00) as a Home Manager LaunchAgent for `ci` and prunes DerivedData (>7 days), Archives (>14 days), iOS DeviceSupport (>30 days), unavailable simulators, CoreSimulator/CocoaPods caches, runner `_diag`/`_temp` leftovers and the user's Nix profile generations older than 14 days. Logs go to `~/Library/Logs/buildbox/ci-janitor.log`.

---

## 10. Troubleshooting & Done Criteria

| Symptom / Error | Root Cause | Fix |
| :--- | :--- | :--- |
| `The Tailscale SSH server does not run in sandboxed Tailscale GUI builds` | Installed Mac App Store or GUI `Tailscale.app` | Uninstall GUI cask/app, `brew install tailscale`, `sudo brew services start tailscale`, `sudo tailscale up --ssh` |
| `Connection closed by <lan-ip> port 22` on macOS `sshd` for `ci` | Standard non-admin user missing from macOS Remote Login ACL (`com.apple.access_ssh`) | Use Tailscale SSH (`ssh ci@<mac-ci-host>`), or on LAN run `sudo dseditgroup -o edit -a ci -t user com.apple.access_ssh` |
| `xcodebuild` fails on wrong `SDKROOT` or unknown Clang flag | Run directly inside Nix `mkShell` | Use `pkgs.mkShellNoCC` on Darwin and wrap Xcode calls with `ci-xcode-exec` |
| `codesign` hangs or throws `errSecInternalComponent` | Missing `set-key-partition-list`, locked keychain, or `LaunchDaemon` instead of `Aqua` `LaunchAgent` | Run runner via `./svc.sh` inside `ci`'s Aqua GUI session and run `security set-key-partition-list -S apple-tool:,apple:,codesign:` |
| `CoreSimulatorService` connection error | Runner executing outside an Aqua GUI login session | Keep `ci` logged into an Aqua session (auto-login or Fast User Switching) |
| Build killed with `exit 137` on 8 GB M1 | Concurrent builds or too many compile threads | Route all builds through `ci-xcode-exec` (`ci-build-lock`) + `-jobs 4` + `COMPILER_INDEX_STORE_ENABLE=NO`; use `ci-ctl stop` during heavy interactive work |
| `command not found` in runner jobs | `launchd` does not source `~/.zshrc` | Set full `PATH` in `~/runners/<repo>/.env` and restart `./svc.sh` |

### Done When
- [ ] `df -h /` has **>= 30–40 GB free** with pinned `Xcode.app` + 1 arm64 iOS Simulator runtime installed.
- [ ] `pmset -g` shows `sleep 0`, `autorestart 1`, `womp 1`; `ssh ci@<mac-ci-host>` works over Tailscale.
- [ ] `ci` is non-admin, excluded from Nix `trusted-users`, has an active Aqua session + `ci.keychain-db`, and `ci-build-lock` serializes concurrent invocations.
- [ ] Registered `LaunchAgent` runners show **Idle / Online** in GitHub Actions, **zero** `self-hosted` workflows trigger on `pull_request` / `pull_request_target`, and signing secrets sit behind `apple-release` Required Reviewers.
