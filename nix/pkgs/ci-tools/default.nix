# CI host helpers that used to live as heredocs in docs/plans/plan-5. Now they
# are versioned, shellchecked by writeShellApplication, pinned by flake.lock and
# installed by Home Manager / nix-darwin instead of copied into /Users/Shared.
{
  lib,
  stdenv,
  symlinkJoin,
  writeShellApplication,
  coreutils,
  findutils,
  flock,
  gawk,
}:

let
  inherit (stdenv.hostPlatform) isDarwin;

  # Shared by interactive builds and every runner on the machine. The directory
  # is created 1777 by the darwin module / Fedora host module.
  defaultLockFile =
    if isDarwin then "/Users/Shared/ci-lock/xcode.lock" else "/run/buildbox-ci-lock/build.lock";

  ci-build-lock = writeShellApplication {
    name = "ci-build-lock";
    runtimeInputs = [
      coreutils
      flock
    ];
    text = ''
      # Serialise heavy builds (xcodebuild, dart2wasm, ...) machine-wide so two
      # jobs never exhaust RAM at once. Usage: ci-build-lock <command> [args...]
      lock_file="''${CI_BUILD_LOCK_FILE:-${defaultLockFile}}"
      if [ "$#" -eq 0 ]; then
        echo "Usage: ci-build-lock <command> [args...]" >&2
        exit 2
      fi
      mkdir -p "$(dirname "$lock_file")"
      # World-writable lock file so the admin user and `ci` share one mutex.
      (umask 000 && touch "$lock_file") 2>/dev/null || true
      exec 9>>"$lock_file"
      if ! flock -n 9; then
        echo "[ci-build-lock] waiting for $lock_file ..." >&2
        start=$(date +%s)
        flock 9
        echo "[ci-build-lock] acquired after $(( $(date +%s) - start ))s" >&2
      fi
      printf 'pid=%s user=%s cmd=%s\n' "$$" "''${USER:-?}" "$*" >"$lock_file.owner" 2>/dev/null || true
      "$@"
    '';
  };

  ci-xcode-exec = writeShellApplication {
    name = "ci-xcode-exec";
    runtimeInputs = [
      coreutils
      gawk
      ci-build-lock
    ];
    text = ''
      # Free-space guard + build lock + caffeinate + a clean Apple toolchain env,
      # so nothing from a Nix shell (SDKROOT, NIX_*, DYLD_*) leaks into xcodebuild.
      min_free_gb="''${CI_MIN_FREE_GB:-25}"
      free_gb=$(( $(df -k / | awk 'NR==2 {print $4}') / 1024 / 1024 ))
      if [ "$free_gb" -lt "$min_free_gb" ]; then
        echo "Aborting: only ''${free_gb} GiB free on / (minimum ''${min_free_gb} GiB)." >&2
        exit 1
      fi
      developer_dir="''${CI_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
      exec ci-build-lock /usr/bin/caffeinate -s /usr/bin/env \
        -u SDKROOT -u CC -u CXX -u LD -u AR \
        -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS -u NIX_CC -u NIX_BINTOOLS \
        -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH \
        DEVELOPER_DIR="$developer_dir" "$@"
    '';
  };

  ci-ctl = writeShellApplication {
    name = "ci-ctl";
    runtimeInputs = [ coreutils ];
    text =
      if isDarwin then
        ''
          # Pause / resume this user's runner LaunchAgents (e.g. before heavy interactive work).
          action="''${1:-status}"
          domain="gui/$(id -u)"
          agents_dir="$HOME/Library/LaunchAgents"
          shopt -s nullglob
          for plist in "$agents_dir"/org.nix-community.home.github-runner-*.plist; do
            label="$(basename "$plist" .plist)"
            case "$action" in
              start) launchctl bootstrap "$domain" "$plist" 2>/dev/null || launchctl kickstart "$domain/$label" ;;
              stop) launchctl bootout "$domain/$label" 2>/dev/null || true ;;
              status)
                if launchctl print "$domain/$label" >/dev/null 2>&1; then
                  echo "$label: loaded"
                else
                  echo "$label: stopped"
                fi
                ;;
              *) echo "Usage: ci-ctl [start|stop|status]" >&2; exit 2 ;;
            esac
          done
        ''
      else
        ''
          # Pause / resume this user's runner services (e.g. before heavy interactive work).
          action="''${1:-status}"
          case "$action" in
            start | stop | status) ;;
            *) echo "Usage: ci-ctl [start|stop|status]" >&2; exit 2 ;;
          esac
          if [ "$action" = status ]; then
            systemctl --user list-units --all 'github-runner-*.service' --no-pager
          else
            systemctl --user "$action" 'github-runner-*.service'
          fi
        '';
  };

  ci-janitor = writeShellApplication {
    name = "ci-janitor";
    runtimeInputs = [
      coreutils
      findutils
    ];
    text = ''
      # Weekly disk hygiene for a CI user. Store-wide GC is handled by the Nix
      # daemon itself (min-free / max-free in nix.custom.conf); this only drops
      # this user's old profile generations and build leftovers.
      echo "[ci-janitor] starting at $(date)"
      df -h / || true

      runner_root="''${XDG_DATA_HOME:-$HOME/.local/share}/github-runner"
      if [ -d "$runner_root" ]; then
        find "$runner_root" -path '*/_diag/*' -type f -mtime +7 -delete 2>/dev/null || true
        find "$runner_root" -path '*/work/_temp/*' -mtime +2 -delete 2>/dev/null || true
      fi
    ''
    + lib.optionalString isDarwin ''
      dev="$HOME/Library/Developer"
      find "$dev/Xcode/DerivedData" -mindepth 1 -maxdepth 1 -mtime +7 -exec rm -rf {} + 2>/dev/null || true
      find "$dev/Xcode/Archives" -mindepth 1 -maxdepth 2 -mtime +14 -exec rm -rf {} + 2>/dev/null || true
      find "$dev/Xcode/iOS DeviceSupport" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} + 2>/dev/null || true
      /usr/bin/xcrun simctl delete unavailable 2>/dev/null || true
      rm -rf "$dev/CoreSimulator/Caches/"* "$HOME/Library/Caches/CocoaPods/"* 2>/dev/null || true
    ''
    + lib.optionalString (!isDarwin) ''
      if command -v podman >/dev/null 2>&1; then
        podman system prune --force --filter until=168h || true
      fi
    ''
    + ''
      nix-collect-garbage --delete-older-than 14d || true
      df -h / || true
    '';
  };
in
symlinkJoin {
  name = "buildbox-ci-tools";
  paths = [
    ci-build-lock
    ci-ctl
    ci-janitor
  ]
  ++ lib.optional isDarwin ci-xcode-exec;
  passthru = {
    inherit defaultLockFile;
  };
  meta = {
    description = "Buildbox CI host helpers (build lock, Xcode env sanitiser, runner control, janitor)";
    platforms = lib.platforms.unix;
  };
}
