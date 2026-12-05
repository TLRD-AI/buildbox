# Managing Buildbox from Your Phone (AI Tasks & Output Viewing)

This guide shows how `buildbox` turns a Fedora Atomic workstation into a **phone-manageable AI build box** with **zero open LAN/WAN ports**, **persistent AI agent sessions**, and **live mobile output browsing & WebDAV sync**.

---

## Architecture: Two Planes Over One Zero-Trust Tunnel

```text
  +---------------------------+
  |   Phone (Android / iOS)   |
  |  * SSH: Termius / Blink   |
  |  * Web: Browser           |
  |  * WebDAV: Obsidian/Markor|
  +-------------+-------------+
                |  Encrypted Pangolin Tunnel (WireGuard)
                v
  +---------------------------+
  |  Pangolin Control Plane   |  (Self-hosted VPS, e.g. https://pangolin.example.com)
  |  * Private HTTP Resource  |---> http://127.0.0.1:8080
  |  * Private TCP Resource   |---> 127.0.0.1:22 (key-only sshd)
  +-------------+-------------+
                |  Outbound-only Newt tunnel (no router port forwarding)
                v
  +-------------------------------------------------------------------+
  |  Fedora Atomic Workstation (loginctl enable-linger "$USER")       |
  |                                                                   |
  |  [Output Plane] Home Manager systemd --user services (nixpkgs)    |
  |   * pangolin-newt        (userspace WireGuard site connector)     |
  |   * filebrowser-quantum  (127.0.0.1:8080, serves ~/Documents/dev) |
  |                                                                   |
  |  [AI Control Plane] Host User Session                             |
  |   * sshd (key-only) -> ai-session / tmux (~/.config/tmux/tmux.conf)|
  |   * systemd-run --user (headless background AI jobs + journalctl) |
  |   * Full access to NVIDIA GPU, Determinate Nix, & ~/Documents/dev |
  +-------------------------------------------------------------------+
```

Why this split works well on a phone:
- **Zero exposed ports:** `pangolin-newt` dials out to your Pangolin server. Your home router needs zero port forwards, and FileBrowser only binds `127.0.0.1:8080`.
- **Same everywhere:** the identical Home Manager modules run these as LaunchAgents on the Mac, pinned by `flake.lock`.
- **Survives phone sleep & network switches:** AI coding agents (Claude Code, Gemini CLI, Codex, OpenCode) and long builds run inside `tmux` or `systemd-run --user` with `loginctl enable-linger`. Locking your phone or switching Wi-Fi/5G never kills the task.
- **Rich output viewing without SSH scrolling pain:** Markdown reports, diffs, plots, screenshots, JSON logs, and build artifacts written under `~/Documents/dev` appear immediately in **FileBrowser Quantum** (Web UI + `/dav/dev/` WebDAV).

---

## 1. Workstation Setup

Both services come with the `workstation` profile (no `sudo` required):

```bash
nix run .#home-manager -- switch --flake .#bmw@fedora-kinoite
```

This installs and starts:
- **`filebrowser-quantum.service`** with a generated `~/.config/filebrowser/config.yaml` (serves `~/Documents/dev` read-write as source `dev` with WebDAV; `.git`, `node_modules`, `.venv`, `.env*`, keys and other secrets hidden)
- **`pangolin-newt.service`** (waits until `~/.config/pangolin/newt.env` exists)
- **Phone-friendly `tmux` config** (touch/mouse scrolling, 50k line scrollback, OSC-52 clipboard passthrough, `aggressive-resize`, compact status bar)
- **`ai-session`** on your `PATH`

Enable linger so the services stay alive after logout/reboot:

```bash
loginctl enable-linger "$USER"
```

---

## 2. Connect the Pangolin Private Tunnel

1. **Configure Newt credentials** (never commit real secrets to Git):
   ```bash
   install -m 600 docs/newt.env.example ~/.config/pangolin/newt.env
   $EDITOR ~/.config/pangolin/newt.env
   systemctl --user restart pangolin-newt.service
   ```
2. **Create two Private Resources** in your Pangolin dashboard for this site:
   - **Output Plane (Private HTTP Resource):** target `http://127.0.0.1:8080` (for example `files.internal`).
   - **AI Control Plane (Private Host/TCP Resource):** target `127.0.0.1` port `22` (key-only authentication recommended; disable password auth in `/etc/ssh/sshd_config.d/`).
3. **Install the Pangolin mobile app** on your phone, sign in, and enable **Override DNS / Enable Aliases** so private hostnames resolve while connected.

---

## 3. Running AI Tasks from Your Phone

Connect with your mobile SSH client (Termius, Blink, ConnectBot) over the Pangolin tunnel and use `ai-session`:

```bash
# Attach to (or create) the persistent 'ai' tmux session in ~/Documents/dev
ai-session

# Attach to a project-specific session (e.g. 'tlrd' or 'research')
ai-session tlrd

# Launch an interactive agent in a detached tmux session/window
ai-session run review "cd ~/Documents/dev/myrepo && claude"

# Launch a headless background job managed by systemd --user
ai-session bg nightly-eval "cd ~/Documents/dev/myrepo && nix develop -c pytest"

# Check active tmux sessions and running ai-* systemd units
ai-session list

# Tail logs from a headless background job
ai-session logs nightly-eval
```

**Tip:** Save `ai-session` as your mobile SSH client's **startup command / snippet**. Every time you tap the host on your phone, you land directly back inside your live AI workspace.

---

## 4. Viewing & Syncing Outputs on Your Phone

### Web UI (Zero Extra Apps)
Open your FileBrowser Private HTTP URL (e.g. `https://files.internal`) in your phone browser:
- **First-time setup:** Fetch the bootstrap admin password from `journalctl --user -u filebrowser-quantum.service`, sign in at `http://127.0.0.1:8080` (or your private URL), change the admin password, and generate an API token under **Settings → API Tokens**.
- Browse `~/Documents/dev` in dark mode with `.git`, `node_modules`, `target`, and `.venv` filtered out.
- Preview Markdown reports, code diffs, JSON files, PNG/SVG charts, and logs directly on mobile.

### WebDAV (Native Mobile Apps)
Point any WebDAV-capable mobile app (Obsidian, Markor, iA Writer, Working Copy, or a mobile file manager) at:
- **URL:** `https://<your-private-url>/dav/dev/`
- **Username:** your FileBrowser username
- **Password:** the raw API token from **Settings → API Tokens**

---

## 5. Security Checklist

- **No open firewall/router ports:** Both FileBrowser and SSH are reachable only through your authenticated Pangolin Private Resources.
- **Unprivileged user services:** `filebrowser-quantum` and `pangolin-newt` run as your user with `NoNewPrivileges=true`, from nixpkgs binaries pinned by `flake.lock` (no `:latest` images, no registry auto-updates). Newt credentials are read at runtime from `~/.config/pangolin/newt.env` and never enter `/nix/store`.
- **Key-only SSH + API tokens for WebDAV:** Keep SSH password authentication disabled and use dedicated FileBrowser API tokens rather than your main password in mobile WebDAV apps.
- **No secrets in Git:** `~/.config/pangolin/newt.env` and `~/.config/filebrowser/config.yaml` live outside the repo; `scripts/check_secrets.sh` blocks accidental commits.
