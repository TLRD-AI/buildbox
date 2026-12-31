# shellcheck shell=bash
# Body of buildbox-host-switch. `TREE` (the rendered /etc tree) is prepended by Nix.
#
#   buildbox-host-switch            apply the declared /etc layer
#   buildbox-host-switch --dry-run  show what would change, touch nothing
#   buildbox-host-switch --rollback remove every managed file and restore backups
#
# Build as your user, run as root:
#   nix build .#host-switch && sudo ./result/bin/buildbox-host-switch

STATE_DIR=/var/lib/buildbox
OLD_MANIFEST="$STATE_DIR/manifest"
NEW_MANIFEST="$TREE/manifest"
GCROOT=/nix/var/nix/gcroots/buildbox-host-etc
BACKUP_SUFFIX=.buildbox-backup
MODE=apply

for arg in "$@"; do
  case "$arg" in
    --dry-run) MODE=dry-run ;;
    --rollback) MODE=rollback ;;
    -h | --help)
      sed -n '2,9p' "$0" 2>/dev/null || true
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

# shellcheck disable=SC1091
. "$TREE/settings"

if [ "$MODE" != dry-run ] && [ "$(id -u)" -ne 0 ]; then
  echo "buildbox-host-switch must run as root (sudo ./result/bin/buildbox-host-switch)" >&2
  exit 1
fi

say() { printf '%s\n' "$*"; }

private_state_dir() {
  if [ -n "${BUILDBOX_PRIVATE_DIR:-}" ]; then
    printf '%s\n' "$BUILDBOX_PRIVATE_DIR"
  elif [ -d "$PWD/../buildbox-private/hosts" ]; then
    printf '%s\n' "$PWD/../buildbox-private/hosts/$(hostname -s 2>/dev/null || echo localhost)"
  else
    printf '%s\n' "$PWD/.local/state"
  fi
}

commit_etc() {
  local msg="$1"
  if command -v etckeeper >/dev/null 2>&1; then
    [ -d /etc/.git ] || etckeeper init
    etckeeper commit "$msg" >/dev/null 2>&1 || true
  else
    if [ ! -d /etc/.git ]; then
      git -C /etc init -q
      chmod 700 /etc/.git
      cat >/etc/.gitignore <<'GITIGNORE'
shadow
shadow-
gshadow
gshadow-
passwd-
group-
subuid-
subgid-
.pwd.lock
ssh/ssh_host_*_key
pki/*/private/*
pangolin/*.env
GITIGNORE
      git -C /etc config user.name "Buildbox Etc Tracker"
      git -C /etc config user.email "buildbox@localhost"
    fi
    # Secrets this layer writes must never land in the /etc snapshot (older trees
    # were initialised before this line existed, so add it idempotently).
    grep -qxF 'pangolin/*.env' /etc/.gitignore 2>/dev/null || echo 'pangolin/*.env' >>/etc/.gitignore
    git -C /etc rm -q --cached --ignore-unmatch 'pangolin/*.env' >/dev/null 2>&1 || true
    git -C /etc add -A
    if ! git -C /etc diff --cached --quiet; then
      git -C /etc commit -q -m "$msg"
      say "  ✔ /etc snapshot: $msg"
    fi
  fi
  # Raw ostree config-diff names Wi-Fi networks and host ids: private repo only.
  if command -v ostree >/dev/null 2>&1; then
    local out
    out="$(private_state_dir)"
    mkdir -p "$out"
    ostree admin config-diff >"$out/ostree-etc-diff.txt" 2>/dev/null || true
    if [ -n "${SUDO_USER:-}" ]; then
      chown -R "$SUDO_USER:" "$out" 2>/dev/null || true
    fi
  fi
}

relabel() {
  if command -v restorecon >/dev/null 2>&1; then
    restorecon -F "$@" 2>/dev/null || true
  fi
}

manifest_paths() { cut -f2 "$1"; }

CHANGED=()
mark_changed() { CHANGED+=("$1"); }
changed() {
  local p
  for p in "${CHANGED[@]}"; do
    # shellcheck disable=SC2254 # $1 is a deliberate glob
    case "$p" in $1) return 0 ;; esac
  done
  return 1
}

post_actions() {
  systemctl daemon-reload || true
  if changed 'sysctl.d/*'; then sysctl --system >/dev/null || say "  ⚠ sysctl --system reported errors (see above)"; fi
  if changed 'udev/*'; then
    udevadm control --reload-rules || true
    udevadm trigger --subsystem-match=cpu --subsystem-match=hidraw || true
  fi
  if changed 'tmpfiles.d/*' && [ -f /etc/tmpfiles.d/buildbox.conf ]; then systemd-tmpfiles --create /etc/tmpfiles.d/buildbox.conf || true; fi
  if changed 'systemd/journald.conf.d/*'; then systemctl restart systemd-journald.service || true; fi
  if changed 'systemd/zram-generator.conf.d/*'; then
    say "  ℹ zram settings change on next boot (or: systemctl restart systemd-zram-setup@zram0)"
  fi
  if changed 'modules-load.d/*'; then
    for mod in $KERNEL_MODULES; do modprobe "$mod" 2>/dev/null || say "  ⚠ could not load kernel module $mod"; done
  fi
  if changed 'ssh/*'; then
    if sshd -t; then systemctl try-reload-or-restart sshd.service || true; else say "  ⚠ sshd -t failed: sshd not reloaded"; fi
  fi
  if changed 'nix/*'; then
    systemctl try-restart nix-daemon.service determinate-nixd.service 2>/dev/null || true
  fi
}

apply_workload() {
  local tuned="$1" epp="$2" f
  if command -v tuned-adm >/dev/null 2>&1; then
    tuned-adm profile "$tuned" || tuned-adm profile balanced || true
  fi
  for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
    if [ -w "$f" ]; then echo "$epp" >"$f" 2>/dev/null || true; fi
  done
}

if [ "$MODE" = rollback ]; then
  commit_etc "Pre buildbox-host-switch rollback"
  if [ -f "$OLD_MANIFEST" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      dest="/etc/$rel"
      rm -f "$dest"
      if [ -e "$dest$BACKUP_SUFFIX" ]; then mv "$dest$BACKUP_SUFFIX" "$dest"; relabel "$dest"; fi
      mark_changed "$rel"
      say "  - $dest"
    done < <(manifest_paths "$OLD_MANIFEST")
    rm -f "$OLD_MANIFEST" "$GCROOT"
  fi
  systemctl disable buildbox-nvidia-cdi.service 2>/dev/null || true
  systemctl disable --now buildbox-pangolin-client.service 2>/dev/null || true
  CHANGED+=('sysctl.d/x' 'udev/x' 'systemd/journald.conf.d/x' 'nix/x' 'ssh/x')
  post_actions
  apply_workload balanced balance_performance
  commit_etc "Rollback buildbox host layer"
  say "✅ Buildbox host layer rolled back"
  exit 0
fi

[ "$MODE" = dry-run ] || commit_etc "Pre buildbox-host-switch snapshot"

# 1. Files that left the configuration (or legacy imperative installs)
stale=()
if [ -f "$OLD_MANIFEST" ]; then
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    grep -qxF "$rel" <(manifest_paths "$NEW_MANIFEST") || stale+=("$rel")
  done < <(manifest_paths "$OLD_MANIFEST")
fi
for rel in $LEGACY_PATHS; do
  [ -e "/etc/$rel" ] && stale+=("$rel")
done
for rel in "${stale[@]}"; do
  dest="/etc/$rel"
  if [ "$MODE" = dry-run ]; then say "  would remove $dest"; continue; fi
  rm -f "$dest"
  if [ -e "$dest$BACKUP_SUFFIX" ]; then mv "$dest$BACKUP_SUFFIX" "$dest"; relabel "$dest"; fi
  mark_changed "$rel"
  say "  - $dest"
done

# 2. Install / update declared files
while IFS=$'\t' read -r mode rel; do
  [ -n "$rel" ] || continue
  src="$TREE/etc/$rel"
  dest="/etc/$rel"
  if [ -f "$dest" ] && cmp -s "$src" "$dest"; then
    if [ "$(stat -c '%a' "$dest")" != "${mode#0}" ]; then
      if [ "$MODE" = dry-run ]; then say "  would chmod $mode $dest"; else chmod "$mode" "$dest"; fi
    fi
    continue
  fi
  if [ "$MODE" = dry-run ]; then
    say "  would write $dest"
    if [ -f "$dest" ]; then diff -u "$dest" "$src" || true; fi
    continue
  fi
  # First takeover of a file someone else wrote (e.g. the Determinate installer's
  # nix.custom.conf, or an older apply_host_tuning.sh run): keep a backup.
  if [ -e "$dest" ] && { [ ! -f "$OLD_MANIFEST" ] || ! grep -qxF "$rel" <(manifest_paths "$OLD_MANIFEST"); }; then
    if ! cmp -s "$src" "$dest"; then cp -a "$dest" "$dest$BACKUP_SUFFIX"; fi
  fi
  install -D -m "$mode" "$src" "$dest"
  relabel "$dest"
  mark_changed "$rel"
  say "  + $dest"
done <"$NEW_MANIFEST"

if [ "$MODE" = dry-run ]; then
  say "Dry run: tuned=$TUNED_PROFILE epp=$EPP linger=[$LINGER_USERS] kvm=[$KVM_USERS] modules=[$KERNEL_MODULES] nvidia_cdi=$NVIDIA_CDI pangolin_client=$PANGOLIN_CLIENT creds_from=${PANGOLIN_CLIENT_CREDS_USER:-none}"
  exit 0
fi

mkdir -p "$STATE_DIR"
cp "$NEW_MANIFEST" "$OLD_MANIFEST.tmp"
cut -f2 "$OLD_MANIFEST.tmp" >"$OLD_MANIFEST"
rm -f "$OLD_MANIFEST.tmp"
# Keep the rendered tree (and the store paths its units reference) alive across GC.
ln -sfn "$TREE" "$GCROOT"

# 3. Runtime state that has no file representation
post_actions
apply_workload "$TUNED_PROFILE" "$EPP"
for user in $LINGER_USERS; do
  if id "$user" >/dev/null 2>&1; then
    loginctl enable-linger "$user" || say "  ⚠ could not enable linger for $user"
  else
    say "  ℹ user '$user' does not exist yet: sudo useradd --create-home $user (see docs/ci-runners.md)"
  fi
done
for user in $KVM_USERS; do
  id "$user" >/dev/null 2>&1 || continue
  if ! grep -q '^kvm:' /etc/group && grep -q '^kvm:' /usr/lib/group 2>/dev/null; then
    grep '^kvm:' /usr/lib/group >>/etc/group
  fi
  if grep -q '^kvm:' /etc/group && ! id -nG "$user" | tr ' ' '\n' | grep -qx kvm; then
    usermod -aG kvm "$user" && say "  + $user added to kvm (log out and back in)"
  fi
done
if [ -e /dev/nvidiactl ]; then
  # Keep the GPU initialised between CUDA/GL jobs (no-op if the unit is absent)
  systemctl enable --now nvidia-persistenced.service >/dev/null 2>&1 || true
fi
if [ "$NVIDIA_CDI" = true ]; then
  systemctl enable buildbox-nvidia-cdi.service >/dev/null 2>&1 || true
  if [ -e /dev/nvidiactl ]; then systemctl start buildbox-nvidia-cdi.service || true; fi
fi
# Install the client's root-only env file from PANGOLIN_CLIENT_CREDS_USER's
# ~/.config/pangolin/client.env (chmod 600, kept next to newt.env), so the
# secret is never in git or the Nix store. It must hold a *machine* client's
# credentials: a user device's olmCredentials from `pangolin login` also need that
# user's session token, which a root service at boot doesn't have (the server
# answers 401). Only the three known keys with strictly patterned values are copied,
# because the result is a root service's EnvironmentFile. PANGOLIN_ORG is dropped on
# purpose: with an org set, olm asks for a user token a machine client doesn't have
# and loops on USER_ID_NOT_FOUND (https://github.com/orgs/fosrl/discussions/2409).
sync_pangolin_client_env() {
  local user="$1" home src tmp key val n=0
  home="$(getent passwd "$user" | cut -d: -f6)"
  src="$home/.config/pangolin/client.env"
  if [ -z "$home" ] || [ -L "$src" ] || [ ! -f "$src" ]; then
    say "  ⚠ $src not found: put a machine client's credentials there (host/README.md)"
    return 0
  fi
  tmp="$(umask 077; mktemp)"
  while IFS='=' read -r key val || [ -n "$key" ]; do
    case "$key" in
      PANGOLIN_ENDPOINT) [[ "$val" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || continue ;;
      PANGOLIN_CLIENT_ID | PANGOLIN_CLIENT_SECRET) [[ "$val" =~ ^[A-Za-z0-9_-]+$ ]] || continue ;;
      *) continue ;;
    esac
    printf '%s=%s\n' "$key" "$val" >>"$tmp"
    n=$((n + 1))
  done < <(tr -d '\r' <"$src")
  if [ "$n" -ne 3 ] || [ "$(cut -d= -f1 "$tmp" | sort -u | wc -l)" -ne 3 ]; then
    rm -f "$tmp"
    say "  ⚠ $src needs PANGOLIN_ENDPOINT, PANGOLIN_CLIENT_ID and PANGOLIN_CLIENT_SECRET, once each"
    return 0
  fi
  install -d -m 755 "$(dirname "$PANGOLIN_CLIENT_ENV")"
  if ! cmp -s "$tmp" "$PANGOLIN_CLIENT_ENV"; then
    install -m 600 -o root -g root "$tmp" "$PANGOLIN_CLIENT_ENV"
    relabel "$PANGOLIN_CLIENT_ENV"
    say "  ✔ $PANGOLIN_CLIENT_ENV installed from $src"
  fi
  rm -f "$tmp"
}

if [ "$PANGOLIN_CLIENT" = true ]; then
  if [ -n "$PANGOLIN_CLIENT_CREDS_USER" ]; then sync_pangolin_client_env "$PANGOLIN_CLIENT_CREDS_USER"; fi
  systemctl enable buildbox-pangolin-client.service >/dev/null 2>&1 || true
  if [ -r "$PANGOLIN_CLIENT_ENV" ]; then
    systemctl restart buildbox-pangolin-client.service \
      || say "  ⚠ buildbox-pangolin-client failed to start (journalctl -u buildbox-pangolin-client)"
  else
    say "  ⚠ $PANGOLIN_CLIENT_ENV is missing: the Pangolin client starts once it exists (host/README.md)"
  fi
else
  systemctl disable --now buildbox-pangolin-client.service >/dev/null 2>&1 || true
fi

commit_etc "Apply buildbox host layer"
say "✅ Buildbox host layer applied ($TREE)"
