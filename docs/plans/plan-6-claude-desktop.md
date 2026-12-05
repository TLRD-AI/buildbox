# Plan 6: Claude Desktop (GUI) on Fedora Atomic with Zero Layering

**Goal:** Run Anthropic's **official** Claude Desktop Linux build (Chat, Claude Code Desktop, Cowork) on **Fedora Kinoite 45** without `rpm-ostree` layering, without a distrobox, and without third-party repackaging, using the same Nix-flake discipline as the rest of buildbox: a pinned, hash-verified upstream artifact, a reproducible wrapper, a version-controlled `/etc` delta, and a one-command update path.

**Prerequisites:** Plan 1 (Determinate Nix on Atomic) and Plan 2 (`flake.nix`) completed.

---

## 1. Why This Approach

Anthropic's Linux desktop app is a **beta that officially supports only Debian/Ubuntu**. It ships as a `.deb` from `https://downloads.claude.ai/claude-desktop/apt/stable`, and its docs list Fedora/RHEL as "not in the Linux beta yet". No public RPM or Flatpak exists (`/claude-desktop/rpm*` returns 404, although the maintainer scripts reference internal `rpm-post` hooks).

| Option | Verdict |
| :--- | :--- |
| `rpm-ostree install` an RPM | ❌ Breaks the zero-layering rule; no official RPM exists anyway |
| Ubuntu distrobox + `apt install claude-desktop` + `distrobox-export` | ✅ Officially supported distro, but a second mutable OS to maintain. **Kept as the fallback** (§8) |
| Community Flatpak (Flatpark `com.anthropic.ClaudeDesktop`) | ⚠️ Unofficial remote; the Flatpak sandbox hides host toolchains from Claude Code sessions |
| Community `claude-desktop-rpm` script / `aaddrick/claude-desktop-debian` | ⚠️ Third-party repackaging and update channel |
| **Nix `buildFHSEnv` around the unmodified official `.deb` (this plan)** | ✅ Official bytes pinned by SHA256 from Anthropic's own apt index; reproducible; no host mutation beyond two tracked `/etc` lines for Cowork |

---

## 2. Architecture

```text
 Anthropic apt index (Packages: Version / Filename / SHA256)
        │  scripts/update-claude-desktop.sh  (sort -V, writes source.json)
        ▼
 nix/pkgs/claude-desktop/source.json ──► fetchurl (sha256-verified .deb)
        ▼
 claude-desktop-unwrapped   dpkg-deb --fsys-tarfile | tar  (byte-for-byte payload,
        │                   setuid chrome-sandbox excluded; no patchelf/strip)
        ▼
 claude-desktop (buildFHSEnv / bubblewrap)
   /usr/lib/claude-desktop        ◄── unwrapped payload (path the app expects)
   /usr/lib, /usr/share           ◄── nixpkgs gtk3/nss/libsecret/pipewire/libglvnd/…
   /usr/bin/qemu-system-x86_64    ◄── qemu_kvm          ┐
   /usr/share/OVMF/OVMF_CODE.fd   ◄── OVMF.fd           ├─ Cowork's hard-coded probes
   /usr/bin/virtiofsd             ◄── virtiofsd         ┘
   /usr/bin/xdg-open              ◄── flatpak-xdg-utils (OpenURI portal → host browser)
   /.host/usr  (ro)               ◄── host /usr: ONLY NVIDIA GL/EGL/Vulkan/GBM libs are
                                      symlinked into ~/.cache/buildbox-claude-desktop-gl
                                      by nix/lib/host-nvidia-gl.nix (shared with Chromium)
   FONTCONFIG_FILE                ◄── host /etc/fonts rules + /.host/usr/share/fonts,
                                      private cache (~/.cache/fontconfig-claude-desktop)
   PID/UTS/IPC/net namespaces     ◄── shared with host so the Electron single-instance
                                      lock lets claude:// callbacks reach the open window
        ▼
 ~/.nix-profile/{bin/claude-desktop, share/applications/com.anthropic.Claude.desktop}
   (Plasma already has ~/.nix-profile/share in XDG_DATA_DIRS → menu entry appears)
```

### Key Files

| Path | Purpose |
| :--- | :--- |
| [`nix/pkgs/claude-desktop/default.nix`](../../nix/pkgs/claude-desktop/default.nix) | Unwrapped payload, Cowork firmware layout, fontconfig, launcher, `buildFHSEnv` |
| [`nix/pkgs/claude-desktop/source.json`](../../nix/pkgs/claude-desktop/source.json) | Version + per-arch `Filename`/`SHA256` copied from Anthropic's `Packages` index |
| [`nix/lib/host-nvidia-gl.nix`](../../nix/lib/host-nvidia-gl.nix) | Shared NVIDIA vendor-lib isolation (also used by `buildboxChromium`) |
| [`scripts/update-claude-desktop.sh`](../../scripts/update-claude-desktop.sh) | Bump / `--check` against the apt index |
| [`nix/modules/home/workstation.nix`](../../nix/modules/home/workstation.nix) | `buildbox.workstation.claudeDesktop`: installs the app, shadows its `.desktop` entry, registers `claude://` and the MIME types |
| [`nix/modules/host`](../../nix/modules/host/default.nix) | `kernelModules` (`vhost_vsock` at boot) and `kvmUsers` for Cowork |
| [`nix/inventory.nix`](../../nix/inventory.nix) | `claudeDesktop = true`, `kernelModules = [ "vhost_vsock" ]`, `kvmUsers = [ "bmw" ]` on the Fedora host |
| `flake.nix` | `packages.{x86_64,aarch64}-linux.claude-desktop` (overlay); unfree allowed **by name only** (`allowUnfreePredicate`) |

---

## 3. Phase 1 — Package (✅ done)

```bash
cd ~/Documents/dev/box/buildbox
nix build .#claude-desktop
```

Implementation notes:
- `dpkg-deb -x` fails in the Nix sandbox because it restores `chrome-sandbox`'s setuid bit; the payload is streamed through `tar --no-same-permissions` with that helper excluded. Chromium falls back to its unprivileged user-namespace sandbox.
- `dontFixup = true`: Anthropic's ELF and scripts stay byte-identical; the FHS env provides `/lib64/ld-linux-x86-64.so.2`, `/bin/sh` and all libraries.
- Runtime set mirrors the `.deb` `Depends` (gtk3, nss, libsecret, libnotify, pipewire, libgbm, libxtst, at-spi2-core, xdg-desktop-portal client via D-Bus) and `Recommends` (bubblewrap, socat, openssh, appindicator, qemu, ovmf, virtiofsd).
- `gnome-keyring` is deliberately **not** included: on KDE the app's docs warn it conflicts with KWallet; `libsecret` talks to the host `org.freedesktop.secrets` (ksecretd/KWallet) over the session bus.

## 4. Phase 2 — Install & Desktop Integration (✅ done)

Declarative since the move to Home Manager: `claudeDesktop = true` in [`nix/inventory.nix`](../../nix/inventory.nix), then

```bash
nix profile remove claude-desktop 2>/dev/null || true   # only if it was installed imperatively before
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
```

Activation runs `xdg-mime default com.anthropic.Claude.desktop x-scheme-handler/claude` (required: browser sign-in returns via `claude://`) and installs the MIME XML into `~/.local/share/mime`. `mimeapps.list` stays user-owned; only that key is set.

It also links `~/.local/share/applications/com.anthropic.Claude.desktop`, a copy of the packaged entry with `Exec=~/.nix-profile/bin/claude-desktop`. **Why:** with a Flatpak browser, the `claude://login/google-auth?...` callback is launched by `xdg-desktop-portal`, a long-running GLib process. GLib inotify-watches `~/.nix-profile/share/applications` *through the symlink*, so it never sees entries added by a later profile generation. KDE's chooser (fresh sycoca) offers "Claude", the portal can't resolve the desktop ID, and sign-in silently does nothing. A real directory avoids that, and the `~/.nix-profile/bin` path survives upgrades. After a first install, either log out and back in or run `systemctl --user restart xdg-desktop-portal.service`.

The portal also **remembers per Flatpak app** which handler it last launched for a scheme (`flatpak permissions desktop-used-apps`), and that choice overrides `mimeapps.list`. If a sign-in attempt was routed while the portal couldn't see Claude Desktop, Chrome may get pinned to `claude-code-url-handler` (the Claude Code CLI's `claude-cli://` handler). The journal then shows `Deep link error: Invalid deep link: expected claude-cli:// scheme, got "claude://login/google-auth…"`. Activation repoints such rows. By hand:

```bash
flatpak permission-set desktop-used-apps x-scheme-handler/claude com.google.Chrome com.anthropic.Claude 3 3
```

Per-user Electron flags go in `~/.config/claude-desktop-flags.conf`, one per line (same convention as `host/flatpak/com.google.Chrome/chrome-flags.conf`). The launcher always passes `--ozone-platform-hint=auto`.

## 5. Phase 3 — Verification (✅ done on Kinoite 45 / KDE Wayland / RTX 3070 Ti, driver 620.70.06, 2026-12-05)

| Check | Result |
| :--- | :--- |
| `nix develop -c bash scripts/verify.sh` (incl. refactored Chromium wrapper + new step 6) | ✅ pass |
| `nix flake check --no-build --all-systems` (Darwin outputs unaffected) | ✅ pass |
| Native Wayland window (`XDG_SESSION_TYPE=wayland`, Ozone Wayland backend) | ✅ |
| GPU process maps `/.host/usr/lib64/libEGL_nvidia.so.620.70.06`, `libnvidia-glcore`, `libnvidia-eglcore` | ✅ hardware GL |
| Fonts resolve (no `Could not find any font` after fontconfig fix) | ✅ |
| `claude.ai` frontend loads | ✅ |
| Second launch with `claude://…` exits in ~1.5 s and hands off to running window | ✅ single-instance works across sandboxes |
| Launch from KDE menu entry | ✅ |
| Cowork paths visible in sandbox (`/usr/bin/qemu-system-x86_64`, `/usr/share/OVMF/OVMF_CODE.fd`, `/usr/bin/virtiofsd`) | ✅ present (VM boot not yet tested; see Phase 4) |
| Sign-in persists across restart (KWallet via libsecret) | ⏳ **manual**: sign in, quit, relaunch |

Note: after startup the app re-execs itself (its `hide-gpu-drivers` crash-fallback logic), so `/proc/<pid>/environ` no longer shows `__EGL_VENDOR_LIBRARY_FILENAMES`; check `/proc/<gpu-pid>/maps` for `libEGL_nvidia` instead. `wp_color_manager` log errors are cosmetic (KWin protocol version mismatch).

## 6. Phase 4 — Cowork Prerequisites (⏳ requires sudo + re-login)

On Fedora Atomic the `kvm` group lives only in `/usr/lib/group` (nss-altfiles), so `usermod -aG kvm` fails until it is materialized in `/etc/group`. `buildbox-host-switch` does this for every user in `kvmUsers`, installs `/etc/modules-load.d/99-buildbox.conf` from `kernelModules`, loads the module right away, and commits `/etc`:

```bash
nix build .#host-switch && sudo ./result/bin/buildbox-host-switch
# log out and back in, then:
bash host/apply_host_tuning.sh   # section [13]
```

Then open Cowork in the app. Its VM files take ~12 GB under the app's data directory. If it reports `Cowork requires QEMU`, the hard-coded probe paths in §2 did not resolve; check `ls /proc/$(pgrep -x claude-desktop | head -1)/root/usr/bin/qemu-system-x86_64`.

## 7. Phase 5 — Updates

The Linux app does not self-update; Debian users get updates through `apt`. Here:

```bash
bash scripts/update-claude-desktop.sh           # rewrites source.json from the apt index
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
```

`scripts/verify.sh` runs `--check` (non-quick mode) and reports when a newer build is published. A scheduled CI job opening a bump PR is a possible follow-up.

## 8. Rollback & Fallback

Set `claudeDesktop = false` (and drop `vhost_vsock` / `kvmUsers` if Cowork is no longer wanted) in `nix/inventory.nix`, then switch Home Manager and the host layer. Home Manager removes the package, the shadowed `.desktop` entry and the MIME XML; `host-switch` removes the modules-load drop-in (kvm membership is left as is).

App data stays in `~/.config/Claude`. The `kvm` group membership is left in place (harmless; remove with `sudo gpasswd -d $USER kvm`).

**Supported-path fallback** if the FHS wrapper regresses on a future release:

```bash
distrobox create --name claude --image docker.io/library/ubuntu:26.04 --nvidia
distrobox enter claude -- bash -c 'sudo apt update && sudo apt install -y curl gnupg && \
  sudo curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc https://downloads.claude.ai/claude-desktop/key.asc && \
  echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" | sudo tee /etc/apt/sources.list.d/claude-desktop.list && \
  sudo apt update && sudo apt install -y --no-install-recommends claude-desktop qemu-system-x86 ovmf virtiofsd && \
  distrobox-export --app claude-desktop'
```

(Verify the key fingerprint `31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE`; `--no-install-recommends` avoids pulling `gnome-keyring`, which conflicts with KWallet.)

## 9. Known Limits (upstream beta)

- No Computer Use or in-app dictation on Linux (use CLI voice dictation).
- Quick Entry global hotkey on Wayland needs the GlobalShortcuts portal (Plasma provides it; untested from inside the FHS env).
- Claude Code sessions run inside the FHS env: tools come from the FHS package set plus `~/.nix-profile/bin` on `PATH`, not host `/usr/bin`. Project devShells apply when the session runs `nix develop` / `direnv exec`.
- The existing native CLI (`~/.local/bin/claude`) is independent and unaffected.
