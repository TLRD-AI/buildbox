{ config, lib, pkgs, ... }:

# Rootless GitHub Actions self-hosted runner as a systemd --user service (Linux only).
#
# Secrets never enter /nix/store: the one-time registration token is read at
# runtime from `tokenFile` (chmod 600) on first start and deleted after a
# successful `config.sh`. The long-lived runner credentials that GitHub issues
# live in `stateDir` (RUNNER_ROOT), outside the repo and the store.
#
# See docs/plans/plan-7-fedora-ci-runner.md.

let
  cfg = config.buildbox.services.githubRunner;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;

  serviceRunner = pkgs.writeShellScriptBin "buildbox-github-runner" ''
    set -euo pipefail
    export RUNNER_ROOT="${cfg.stateDir}"
    mkdir -p "$RUNNER_ROOT" "${cfg.workDir}"
    chmod 700 "$RUNNER_ROOT"

    if [ ! -s "$RUNNER_ROOT/.runner" ]; then
      token_file="${cfg.tokenFile}"
      if [ ! -r "$token_file" ]; then
        echo "github-runner: not registered and no token at $token_file; waiting" >&2
        sleep 60
        exit 0
      fi
      token="$(tr -d '[:space:]' < "$token_file")"
      ${cfg.package}/bin/config.sh \
        --unattended \
        --url ${lib.escapeShellArg cfg.url} \
        --token "$token" \
        --name ${lib.escapeShellArg cfg.name} \
        --labels ${lib.escapeShellArg (lib.concatStringsSep "," cfg.labels)} \
        --runnergroup ${lib.escapeShellArg cfg.runnerGroup} \
        --work ${lib.escapeShellArg cfg.workDir} \
        --disableupdate \
        --replace \
        ${lib.optionalString cfg.ephemeral "--ephemeral"}
      unset token
      rm -f "$token_file"
    fi

    exec ${cfg.package}/bin/Runner.Listener run --startuptype service
  '';

  # Prune per-job scratch, old diagnostics and stale tool caches so a nearly full
  # /home does not wedge the desktop. Checkouts under _work/<repo> are kept for speed.
  janitor = pkgs.writeShellScriptBin "buildbox-github-runner-janitor" ''
    set -euo pipefail
    find "${cfg.stateDir}/_diag" -type f -mtime +7 -delete 2>/dev/null || true
    find "${cfg.workDir}/_temp" -mindepth 1 -mtime +1 -delete 2>/dev/null || true
    find "${cfg.workDir}/_actions" -mindepth 2 -maxdepth 2 -type d -mtime +30 \
      -exec rm -rf {} + 2>/dev/null || true
    # Drop checkouts untouched for longer than the retention window
    find "${cfg.workDir}" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -mtime +${toString cfg.workRetentionDays} \
      -exec rm -rf {} + 2>/dev/null || true
  '';
in
{
  options.buildbox.services.githubRunner = {
    enable = lib.mkEnableOption "rootless GitHub Actions self-hosted runner (systemd --user)";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.github-runner;
      defaultText = lib.literalExpression "pkgs.github-runner";
      description = "Runner package. Bump flake.lock to stay within GitHub's supported runner versions (self-update is disabled).";
    };

    url = lib.mkOption {
      type = lib.types.str;
      example = "https://github.com/TLRD-AI";
      description = "Organization or repository URL the runner registers to.";
    };

    name = lib.mkOption {
      type = lib.types.str;
      default = "fedora-kinoite";
      description = "Runner name shown in GitHub.";
    };

    labels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "kinoite" "nix" ];
      description = "Extra labels (GitHub adds self-hosted, Linux and X64 automatically).";
    };

    runnerGroup = lib.mkOption {
      type = lib.types.str;
      default = "Default";
      description = "Org runner group. On GitHub Free only `Default` exists; keep its 'Allow public repositories' off.";
    };

    ephemeral = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Register with --ephemeral (one job, then deregister). Needs a fresh token per job, so off by default.";
    };

    tokenFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.configHome}/github-runner/registration-token";
      description = "chmod 600 file holding the one-time registration token; deleted after registration.";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.dataHome}/github-runner";
      description = "RUNNER_ROOT: runner credentials (.runner, .credentials*) and _diag logs.";
    };

    workDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.cacheHome}/github-runner/_work";
      description = "Job working directory.";
    };

    workRetentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 14;
      description = "Delete checkouts under workDir untouched for this many days.";
    };

    memoryHigh = lib.mkOption {
      type = lib.types.str;
      default = "10G";
      description = "systemd MemoryHigh for the runner and its jobs (throttles before the desktop swaps).";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "14G";
      description = "systemd MemoryMax for the runner and its jobs (OOM-kills the job, not the desktop).";
    };
  };

  config = lib.mkIf (cfg.enable && isLinux) {
    home.packages = [ janitor ];

    home.activation.ensureGithubRunnerDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "${builtins.dirOf cfg.tokenFile}" "${cfg.stateDir}"
      run chmod 700 "${builtins.dirOf cfg.tokenFile}" "${cfg.stateDir}"
    '';

    systemd.user.services.github-runner = {
      Unit = {
        Description = "GitHub Actions self-hosted runner (${cfg.name})";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
      };
      Service = {
        ExecStart = "${serviceRunner}/bin/buildbox-github-runner";
        Restart = "always";
        RestartSec = 10;
        KillMode = "mixed";
        KillSignal = "SIGINT";
        TimeoutStopSec = "5min";
        # Jobs get the Nix profile + rootless Podman as `docker`
        Environment = [
          "PATH=${config.home.homeDirectory}/.nix-profile/bin:/nix/var/nix/profiles/default/bin:/usr/local/bin:/usr/bin:/bin"
          "DOCKER_HOST=unix://%t/podman/podman.sock"
          "DOCKER_BUILDKIT=0"
          "COMPOSE_BAKE=false"
          "RUNNER_ALLOW_RUNASROOT=0"
        ];
        # Keep the workstation responsive while CI runs
        Nice = 10;
        CPUWeight = 50;
        IOWeight = 50;
        MemoryHigh = cfg.memoryHigh;
        MemoryMax = cfg.memoryMax;
        NoNewPrivileges = true;
      };
      Install = {
        WantedBy = [ "default.target" ];
      };
    };

    systemd.user.services.github-runner-janitor = {
      Unit.Description = "Prune GitHub runner scratch and stale checkouts";
      Service = {
        Type = "oneshot";
        ExecStart = "${janitor}/bin/buildbox-github-runner-janitor";
        Nice = 19;
      };
    };

    systemd.user.timers.github-runner-janitor = {
      Unit.Description = "Daily GitHub runner janitor";
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
