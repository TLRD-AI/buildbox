#!/usr/bin/env bash
# ==============================================================================
# Buildbox — Fedora Atomic host status report (read-only, no sudo needed)
# ==============================================================================
# Usage:
#   bash host/apply_host_tuning.sh [--status]
#
# Applying configuration is declarative now:
#   /etc layer (sysctl, zram, journald, coredump, udev EPP, Nix daemon settings,
#   CI lock dir, linger, TuneD workload, NVIDIA CDI):
#       nix build .#host-switch && sudo ./result/bin/buildbox-host-switch
#   per-user (shell env, tmux, ai-session, FileBrowser, Newt, Chrome flags, runners):
#       home-manager switch --flake .#<user>@<host>
# See docs/migration-declarative.md. The old --apply / --rollback /
# --user-desktop modes only print where they went.
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"
TARGET_HOME="$(getent passwd "${TARGET_USER}" 2>/dev/null | cut -d: -f6 || true)"
TARGET_HOME="${TARGET_HOME:-${HOME}}"

if [ -n "${BUILDBOX_PRIVATE_DIR:-}" ]; then
    STATE_DIR="${BUILDBOX_PRIVATE_DIR}"
elif [ -d "${REPO_ROOT}/../buildbox-private/hosts" ]; then
    STATE_DIR="$(cd "${REPO_ROOT}/.." && pwd)/buildbox-private/hosts/$(hostname -s 2>/dev/null || echo localhost)"
else
    STATE_DIR="${REPO_ROOT}/.local/state"
fi
OSTREE_DIFF_OUT="${STATE_DIR}/ostree-etc-diff.txt"

moved() {
    cat >&2 <<MSG
'$1' is now declarative and no longer done by this script:
  /etc layer : nix build .#host-switch && sudo ./result/bin/buildbox-host-switch $2
  user layer : home-manager switch --flake .#${TARGET_USER}@<host>
See docs/migration-declarative.md.
MSG
    exit 1
}

for arg in "$@"; do
    case "$arg" in
        --status) ;;
        --apply) moved --apply "" ;;
        --rollback) moved --rollback "--rollback" ;;
        --user-desktop) moved --user-desktop "" ;;
        --skip-defrag | --skip-toolbox) ;;
        -h | --help)
            sed -n '2,16p' "$0"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

print_status() {
    echo "================================================================"
    echo "🖥️  Buildbox — Live Host & Portability Status"
    echo "================================================================"

    echo ""
    echo "[1] Kernel Sysctl Limits & VM Parameters:"
    sysctl \
        fs.inotify.max_user_instances \
        fs.inotify.max_user_watches \
        vm.swappiness \
        vm.vfs_cache_pressure \
        vm.dirty_background_ratio \
        vm.dirty_ratio \
        kernel.sched_autogroup_enabled 2>/dev/null || true
    sysctl vm.page-cluster 2>/dev/null || true

    echo ""
    echo "[2] CPU Frequency Scaling & Tuned Profile:"
    if [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ]; then
        echo "  scaling_governor              : $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor)"
        echo "  scaling_driver                : $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver)"
        echo "  energy_performance_preference : $(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null || echo 'N/A')"
    fi
    if command -v tuned-adm &> /dev/null; then
        echo "  tuned-adm active              : $(tuned-adm active 2>/dev/null || echo 'unavailable')"
    fi

    echo ""
    echo "[3] Zram Swap Configuration:"
    if command -v zramctl &> /dev/null; then
        zramctl || true
    fi

    echo ""
    echo "[4] Btrfs Home Mount Compression:"
    findmnt --raw -no TARGET,FSTYPE,OPTIONS /var/home 2>/dev/null || findmnt --raw -no TARGET,FSTYPE,OPTIONS /home 2>/dev/null || true

    echo ""
    echo "[5] NVIDIA GPU Persistence & Driver:"
    if command -v nvidia-smi &> /dev/null; then
        nvidia-smi --query-gpu=name,persistence_mode,pstate,temperature.gpu,memory.used,memory.total --format=csv,noheader 2>/dev/null || true
    else
        echo "  nvidia-smi not found"
    fi

    echo ""
    echo "[6] /etc Version Control & Declarative Host Layer (nix/modules/host):"
    echo "  etckeeper binary              : $(command -v etckeeper || echo 'not installed on host')"
    echo "  /etc/.git present             : $([ -d /etc/.git ] && echo 'yes' || echo 'no')"
    if [ -r /var/lib/buildbox/manifest ]; then
        echo "  host-switch manifest          : $(wc -l < /var/lib/buildbox/manifest) managed files"
        local rel
        while IFS= read -r rel; do
            printf '    %-52s %s\n' "/etc/${rel}" "$([ -f "/etc/${rel}" ] && echo ok || echo MISSING)"
        done < /var/lib/buildbox/manifest
    else
        echo "  host-switch manifest          : none (run: nix build .#host-switch && sudo ./result/bin/buildbox-host-switch)"
    fi
    echo "  ostree prepare-root.conf      : $([ -f /etc/ostree/prepare-root.conf ] && echo 'installed' || echo 'not installed')"
    echo "  nix-mkdir.service             : $([ -f /etc/systemd/system/nix-mkdir.service ] && echo 'installed' || echo 'not installed')"
    if [ -e "${TARGET_HOME}/.bashrc.d/99-buildbox-env.sh" ]; then
        echo "  bashrc.d drop-in              : present"
    else
        echo "  bashrc.d drop-in              : missing (home-manager switch)"
    fi

    echo ""
    echo "[7] Nix & /nix Mount Status:"
    if mountpoint -q /nix 2>/dev/null; then
        echo "  /nix mount                    : mounted ($(findmnt --raw -no FSTYPE,SOURCE /nix 2>/dev/null || echo 'mounted'))"
    elif [ -d /nix ]; then
        echo "  /nix mount                    : directory exists (not mounted)"
    else
        echo "  /nix mount                    : not mounted"
    fi
    if command -v nix &> /dev/null; then
        echo "  nix version                   : $(nix --version)"
    elif [ -x /nix/var/nix/profiles/default/bin/nix ]; then
        echo "  nix version                   : $(/nix/var/nix/profiles/default/bin/nix --version) (not in PATH)"
    else
        echo "  nix version                   : not installed"
    fi

    echo ""
    echo "[8] NVIDIA Container CDI Status (Podman GPU Passthrough):"
    if command -v nvidia-ctk &> /dev/null; then
        echo "  nvidia-ctk                    : $(command -v nvidia-ctk)"
    else
        echo "  nvidia-ctk                    : not on PATH (can run via nixpkgs#nvidia-container-toolkit)"
    fi
    if [ -f /etc/cdi/nvidia.yaml ]; then
        echo "  /etc/cdi/nvidia.yaml          : present"
    elif [ -f /var/run/cdi/nvidia.yaml ]; then
        echo "  /var/run/cdi/nvidia.yaml      : present"
    else
        echo "  CDI nvidia.yaml               : absent"
    fi

    if command -v ostree &> /dev/null; then
        echo ""
        echo "[9] Ostree /etc Diff Snapshot (Private Output: ${OSTREE_DIFF_OUT}):"
        if [ -r "${OSTREE_DIFF_OUT}" ]; then
            echo "  Saved snapshot lines          : $(wc -l < "${OSTREE_DIFF_OUT}")"
        else
            echo "  No saved private snapshot yet (written by buildbox-host-switch)."
        fi
    fi

    echo ""
    echo "[10] Desktop, Storage & Chrome Flatpak Status:"
    if df -h /var/home >/dev/null 2>&1; then
        echo "  /var/home usage               : $(df -h --output=used,size,pcent /var/home | tail -n 1 | xargs)"
    fi
    if [ -r /proc/cmdline ]; then
        if grep -q "nvidia-drm.fbdev=0" /proc/cmdline; then
            echo "  kernel cmdline                : nvidia-drm.fbdev=0 present (may expose ghost Unknown-1 output)"
        elif grep -q "nvidia-drm.modeset=1" /proc/cmdline; then
            echo "  kernel cmdline                : nvidia-drm.modeset=1 active"
        fi
    fi
    local chrome_flags="${TARGET_HOME}/.var/app/com.google.Chrome/config/chrome-flags.conf"
    if [ -f "${chrome_flags}" ]; then
        echo "  Chrome Flatpak flags          : installed (${chrome_flags})"
    else
        echo "  Chrome Flatpak flags          : not installed"
    fi
    if command -v flatpak &> /dev/null && flatpak info com.google.Chrome >/dev/null 2>&1; then
        if flatpak override --user --show com.google.Chrome 2>/dev/null | grep -q "NVD_BACKEND=direct"; then
            echo "  Chrome NVD_BACKEND override   : direct"
        else
            echo "  Chrome NVD_BACKEND override   : unset"
        fi
    fi

    echo ""
    echo "[11] Phone Control Plane (Home Manager: filebrowser-quantum + pangolin-newt):"
    if command -v systemctl &> /dev/null && [ "${EUID}" -ne 0 ]; then
        local svc
        for svc in filebrowser-quantum pangolin-newt; do
            printf '  %-30s: %s\n' "${svc}.service" "$(systemctl --user is-active "${svc}.service" 2>/dev/null || true)"
        done
    fi
    local newt_env="${TARGET_HOME}/.config/pangolin/newt.env"
    if [ -f "${newt_env}" ]; then
        echo "  pangolin newt.env             : present (${newt_env})"
    else
        echo "  pangolin newt.env             : not configured (install -m 600 docs/newt.env.example ${newt_env})"
    fi
    # The old Podman Quadlets ran the same services on the same port with the
    # same Newt credentials; both must never run at once.
    local quadlet_dir="${TARGET_HOME}/.config/containers/systemd" unit_file
    for unit_file in pangolin.network filebrowser.container newt.container; do
        if [ -e "${quadlet_dir}/${unit_file}" ] || [ -L "${quadlet_dir}/${unit_file}" ]; then
            printf '  %-30s: LEFTOVER, remove it (docs/migration-declarative.md)\n' "${unit_file}"
        fi
    done
    if command -v loginctl &> /dev/null; then
        local linger_state
        linger_state="$(loginctl show-user "${TARGET_USER}" -p Linger --value 2>/dev/null || echo unknown)"
        printf '  %-30s: %s\n' "user linger (${TARGET_USER})" "${linger_state}"
    fi
    echo "  ai-session helper             : $(command -v ai-session || echo 'not installed')"

    echo ""
    echo "[12] CI Runner Account:"
    local ci_user="${BUILDBOX_CI_USER:-ci}"
    if id "${ci_user}" &> /dev/null; then
        printf '  %-30s: %s\n' "user ${ci_user}" "exists (uid $(id -u "${ci_user}"))"
        printf '  %-30s: %s\n' "linger (${ci_user})" "$(loginctl show-user "${ci_user}" -p Linger --value 2>/dev/null || echo unknown)"
    else
        printf '  %-30s: %s\n' "user ${ci_user}" "missing (sudo useradd --create-home ${ci_user})"
    fi
    if [ -r /etc/nix/nix.custom.conf ]; then
        echo "  nix trusted-users             : $(grep -E '^trusted-users' /etc/nix/nix.custom.conf | cut -d= -f2- | xargs || true)"
    fi
    for unit in "${TARGET_HOME}"/.config/systemd/user/github-runner-*.service; do
        [ -e "${unit}" ] || continue
        unit="$(basename "${unit}")"
        printf '  %-30s: %s\n' "${unit} (${TARGET_USER})" \
            "$(sudo -u "${TARGET_USER}" XDG_RUNTIME_DIR="/run/user/$(id -u "${TARGET_USER}")" systemctl --user is-active "${unit}" 2>/dev/null || echo inactive)"
    done

    echo ""
    echo "[13] Claude Desktop (Home Manager, plan 6) & Cowork Prerequisites:"
    local claude_bin="${TARGET_HOME}/.nix-profile/bin/claude-desktop"
    if [ -x "${claude_bin}" ]; then
        echo "  claude-desktop                : installed ($(readlink -f "${claude_bin}" | sed -E 's#^/nix/store/[a-z0-9]+-##; s#/bin/claude-desktop$##'))"
    else
        echo "  claude-desktop                : not installed (claudeDesktop = true in nix/inventory.nix)"
    fi
    local scheme_handler
    scheme_handler="$(xdg-mime query default x-scheme-handler/claude 2>/dev/null || true)"
    echo "  claude:// scheme handler      : ${scheme_handler:-unset}"
    if id -nG "${TARGET_USER}" 2>/dev/null | tr ' ' '\n' | grep -qx kvm; then
        echo "  kvm group membership          : yes"
    else
        echo "  kvm group membership          : no (add the user to kvmUsers in nix/inventory.nix, run host-switch, re-login)"
    fi
    echo "  /dev/kvm                      : $([ -e /dev/kvm ] && echo present || echo missing)"
    echo "  /dev/vhost-vsock              : $([ -e /dev/vhost-vsock ] && echo present || echo missing)"
    echo "  modules-load.d (buildbox)     : $(cat /etc/modules-load.d/99-buildbox.conf 2>/dev/null | grep -v '^#' | xargs || echo none)"
}

print_status
