# Self-hosted GitHub Actions runners as per-user services, for a dedicated
# non-admin CI account:
#   - Linux (Fedora): systemd --user services (enable linger for the user)
#   - macOS: LaunchAgents limited to the user's Aqua session, which keychain
#     access, codesign and CoreSimulator need
# The runner binary comes from nixpkgs (pinned by flake.lock), so there is no
# "download the latest tarball" step and no self-update (`--disableupdate`).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.ciRunner;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
  home = config.home.homeDirectory;
  stateRoot = "${config.xdg.dataHome}/github-runner";
  logDir = "${home}/Library/Logs/buildbox";

  runnerModule =
    { name, ... }:
    {
      options = {
        url = lib.mkOption {
          type = lib.types.str;
          example = "https://github.com/owner/repo";
          description = "Repository or organization URL the runner registers with.";
        };
        name = lib.mkOption {
          type = lib.types.str;
          default = "${config.home.username}-${name}";
          description = "Runner name shown in GitHub.";
        };
        labels = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra labels (self-hosted, OS and arch labels are added by GitHub).";
        };
        tokenFile = lib.mkOption {
          type = lib.types.str;
          default = "${config.xdg.configHome}/buildbox/runners/${name}.token";
          description = ''
            chmod 600 file holding either a one-hour registration token or a
            fine-grained PAT (github_pat_...) with "Administration: write" on the
            repository. A PAT is required for `ephemeral` runners, since they
            re-register on every start. Never stored in /nix/store.
          '';
        };
        ephemeral = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Re-register after every job so no state leaks between jobs (needs a PAT in tokenFile).";
        };
        replace = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Replace an existing runner with the same name on (re-)registration.";
        };
        runnerGroup = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Runner group (organization runners only).";
        };
        extraPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          description = "Extra packages on the runner's PATH.";
        };
        extraEnvironment = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "Extra environment variables for the runner process.";
        };
        stateDir = lib.mkOption {
          type = lib.types.str;
          default = "${stateRoot}/${name}";
          description = "RUNNER_ROOT: runner credentials (.runner, .credentials*) and _diag logs.";
        };
        workDir = lib.mkOption {
          type = lib.types.str;
          default = "${config.xdg.cacheHome}/github-runner/${name}/_work";
          description = "Job working directory (checkouts, _temp, _actions).";
        };
        cleanWorkOnStart = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Empty workDir every time the runner starts. Turn off on a workstation
            where warm checkouts matter; the janitor then prunes checkouts idle for
            `workRetentionDays`.
          '';
        };
        workRetentionDays = lib.mkOption {
          type = lib.types.ints.positive;
          default = 14;
          description = "Janitor deletes checkouts under workDir untouched for this many days.";
        };
        serviceConfig = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.oneOf [
              lib.types.str
              lib.types.int
              lib.types.bool
            ]
          );
          default = { };
          example = {
            Nice = 10;
            MemoryHigh = "10G";
            MemoryMax = "14G";
          };
          description = "Extra systemd [Service] settings (Linux), e.g. cgroup limits so CI loses to the desktop.";
        };
      };
    };

  basePath =
    lib.makeBinPath (
      [
        pkgs.bashInteractive
        pkgs.coreutils
        pkgs.git
        pkgs.gnutar
        pkgs.gzip
        pkgs.ci-tools
      ]
      ++ cfg.extraPackages
    )
    + ":${config.home.profileDirectory}/bin:/nix/var/nix/profiles/default/bin"
    + (if isDarwin then ":/usr/bin:/bin:/usr/sbin:/sbin" else ":/usr/local/bin:/usr/bin:/bin");

  mkRunner =
    name: r:
    let
      inherit (r) stateDir workDir;
      registration = builtins.toFile "github-runner-${name}.json" (
        builtins.toJSON {
          inherit (r)
            url
            name
            labels
            ephemeral
            replace
            runnerGroup
            ;
        }
      );
      script = pkgs.writeShellApplication {
        name = "github-runner-${name}";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.diffutils
        ];
        text = ''
          state=${lib.escapeShellArg stateDir}
          work=${lib.escapeShellArg workDir}
          token_file=${lib.escapeShellArg r.tokenFile}
          export RUNNER_ROOT="$state"
          mkdir -p "$state" "$work"
          chmod 700 "$state"

          # Adopt a runner registered before this module tracked its registration.
          if [ -f "$state/.runner" ] && [ ! -e "$state/.buildbox-registration.json" ]; then
            cp ${registration} "$state/.buildbox-registration.json"
          fi
          # Re-register when the declared registration changed or the runner is ephemeral.
          if ${lib.boolToString r.ephemeral} || ! cmp -s ${registration} "$state/.buildbox-registration.json"; then
            rm -rf "$state/.runner" "$state"/.credentials* "$state/.buildbox-registration.json"
          fi

          if [ ! -f "$state/.runner" ]; then
            if [ ! -r "$token_file" ]; then
              echo "github-runner-${name}: waiting for a token in $token_file (see docs/ci-runners.md)" >&2
              sleep 300
              exit 1
            fi
            token="$(tr -d '[:space:]' <"$token_file")"
            args=(
              --unattended
              --disableupdate
              --work "$work"
              --url ${lib.escapeShellArg r.url}
              --name ${lib.escapeShellArg r.name}
            )
            ${lib.optionalString (
              r.labels != [ ]
            ) "labels=${lib.escapeShellArg (lib.concatStringsSep "," r.labels)}; args+=(--labels \"$labels\")"}
            ${lib.optionalString r.replace "args+=(--replace)"}
            ${lib.optionalString r.ephemeral "args+=(--ephemeral)"}
            ${lib.optionalString (
              r.runnerGroup != null
            ) "args+=(--runnergroup ${lib.escapeShellArg r.runnerGroup})"}
            case "$token" in
              ghp_* | gho_* | ghs_* | github_pat_*) args+=(--pat "$token") ;;
              *) args+=(--token "$token") ;;
            esac
            ${cfg.package}/bin/Runner.Listener configure "''${args[@]}"
            unset token
            cp ${registration} "$state/.buildbox-registration.json"
            # A registration token is single-use; a PAT is kept for re-registration.
            case "$(tr -d '[:space:]' <"$token_file")" in
              ghp_* | gho_* | ghs_* | github_pat_*) ;;
              *) rm -f "$token_file" ;;
            esac
          fi

          ${lib.optionalString r.cleanWorkOnStart ''
            # Fresh workspace for every start; job checkouts never accumulate.
            find "$work" -mindepth 1 -delete 2>/dev/null || true
          ''}
          exec ${cfg.package}/bin/Runner.Listener run --startuptype service
        '';
      };
      environment = {
        PATH = lib.concatStringsSep ":" (
          lib.optional (r.extraPackages != [ ]) (lib.makeBinPath r.extraPackages) ++ [ basePath ]
        );
        RUNNER_ROOT = stateDir;
        CI_BUILD_LOCK_FILE = pkgs.ci-tools.defaultLockFile;
        LANG = "en_US.UTF-8";
        LC_ALL = "en_US.UTF-8";
      }
      // r.extraEnvironment;
    in
    {
      inherit script environment;
      systemd = {
        Unit = {
          Description = "GitHub Actions runner ${r.name}";
          After = [ "network-online.target" ];
          Wants = [ "network-online.target" ];
        };
        Service = {
          ExecStart = lib.getExe script;
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") environment;
          Restart = "always";
          RestartSec = 10;
          KillMode = "mixed";
          KillSignal = "SIGINT";
          TimeoutStopSec = "5min";
          NoNewPrivileges = true;
        }
        // lib.optionalAttrs (cfg.slice != { }) { Slice = "buildbox-ci.slice"; }
        // r.serviceConfig;
        Install.WantedBy = [ "default.target" ];
      };
      launchd = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe script) ];
          EnvironmentVariables = environment;
          RunAtLoad = true;
          KeepAlive = true;
          # Keychain, codesign and CoreSimulator only work inside a GUI session.
          LimitLoadToSessionType = "Aqua";
          ProcessType = "Standard";
          ThrottleInterval = 30;
          StandardOutPath = "${logDir}/github-runner-${name}.log";
          StandardErrorPath = "${logDir}/github-runner-${name}.log";
        };
      };
    };

  runners = lib.mapAttrs mkRunner cfg.runners;

  # Per-runner pruning that ci-janitor cannot know about (work dirs are configurable).
  runnerPrune = pkgs.writeShellApplication {
    name = "buildbox-runner-prune";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
    ];
    text =
      lib.concatStrings (
        lib.mapAttrsToList (_: r: ''
          state=${lib.escapeShellArg r.stateDir}
          work=${lib.escapeShellArg r.workDir}
          find "$state/_diag" -type f -mtime +7 -delete 2>/dev/null || true
          find "$work/_temp" -mindepth 1 -mtime +1 -delete 2>/dev/null || true
          find "$work/_actions" -mindepth 2 -maxdepth 2 -type d -mtime +30 -exec rm -rf {} + 2>/dev/null || true
          find "$work" -mindepth 1 -maxdepth 1 -type d ! -name '_*' -mtime +${toString r.workRetentionDays} \
            -exec rm -rf {} + 2>/dev/null || true
        '') cfg.runners
      )
      + ''
        ${lib.optionalString cfg.janitor.collectGarbage "${pkgs.ci-tools}/bin/ci-janitor"}
      '';
  };
in
{
  options.buildbox.ciRunner = {
    enable = lib.mkEnableOption "self-hosted GitHub Actions runners and CI hygiene for this (non-admin) user";

    package = lib.mkPackageOption pkgs "github-runner" { };

    runners = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule runnerModule);
      default = { };
      description = "Runners to register and keep running for this user.";
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Packages on PATH for every runner of this user.";
    };

    slice = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.oneOf [
          lib.types.str
          lib.types.int
        ]
      );
      default = { };
      example = {
        MemoryHigh = "10G";
        MemoryMax = "14G";
        CPUWeight = 50;
        IOWeight = 50;
      };
      description = ''
        systemd [Slice] settings for a `buildbox-ci.slice` that holds all of this
        user's runners (Linux). Limits set here are shared, so adding runners runs
        more jobs at once without raising the total CI may take from the desktop.
        Empty means no shared slice.
      '';
    };

    janitor = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Prune runner work dirs, logs and Xcode leftovers on a schedule.";
      };
      schedule = lib.mkOption {
        type = lib.types.str;
        default = "Sun 04:00";
        example = "daily";
        description = "systemd OnCalendar expression (Linux). macOS always runs weekly, Sunday 04:00.";
      };
      collectGarbage = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Also run ci-janitor: Xcode/Podman caches and `nix-collect-garbage
          --delete-older-than 14d` for this user's profiles. Turn off for an
          interactive user who wants older Home Manager generations kept.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home.packages = [ pkgs.ci-tools ];
        home.activation.buildboxRunnerDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] (
          lib.concatStrings (
            lib.mapAttrsToList (_: r: ''
              run mkdir -p ${lib.escapeShellArg (dirOf r.tokenFile)} ${lib.escapeShellArg r.stateDir}
              run chmod 700 ${lib.escapeShellArg (dirOf r.tokenFile)} ${lib.escapeShellArg r.stateDir}
            '') cfg.runners
          )
        );
      }

      (lib.mkIf isLinux {
        systemd.user.services =
          lib.mapAttrs' (name: r: lib.nameValuePair "github-runner-${name}" r.systemd) runners
          // lib.optionalAttrs cfg.janitor.enable {
            ci-janitor = {
              Unit.Description = "Buildbox CI janitor";
              Service = {
                Type = "oneshot";
                ExecStart = lib.getExe runnerPrune;
                Environment = [ "PATH=${basePath}" ];
                Nice = 19;
              };
            };
          };
        systemd.user.slices = lib.mkIf (cfg.slice != { }) {
          buildbox-ci = {
            Unit.Description = "Buildbox CI runners (shared resource limits)";
            Slice = cfg.slice;
          };
        };
        systemd.user.timers = lib.mkIf cfg.janitor.enable {
          ci-janitor = {
            Unit.Description = "Buildbox CI janitor";
            Timer = {
              OnCalendar = cfg.janitor.schedule;
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      })

      (lib.mkIf isDarwin {
        launchd.agents =
          lib.mapAttrs' (name: r: lib.nameValuePair "github-runner-${name}" r.launchd) runners
          // lib.optionalAttrs cfg.janitor.enable {
            ci-janitor = {
              enable = true;
              config = {
                ProgramArguments = [ (lib.getExe runnerPrune) ];
                EnvironmentVariables.PATH = basePath;
                StartCalendarInterval = [
                  {
                    Weekday = 0;
                    Hour = 4;
                    Minute = 0;
                  }
                ];
                StandardOutPath = "${logDir}/ci-janitor.log";
                StandardErrorPath = "${logDir}/ci-janitor.log";
              };
            };
          };

        home.activation.buildboxCiDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run mkdir -p "${logDir}" "${stateRoot}"
        '';

        # Keep Spotlight away from build products.
        home.file = {
          ".local/share/github-runner/.metadata_never_index".text = "";
          "Library/Developer/Xcode/DerivedData/.metadata_never_index".text = "";
          ".cache/.metadata_never_index".text = "";
        };

        # Headless Xcode defaults sized for an 8 GB / 4 performance-core Mac.
        targets.darwin.defaults = {
          NSGlobalDomain.NSAppSleepDisabled = true;
          "com.apple.dt.Xcode" = {
            IDEBuildOperationMaxNumberOfConcurrentCompileTasks = 4;
            ShowBuildOperationDuration = true;
            IDESkipMacroFingerprintValidation = true;
            # Apple has shipped both spellings of this key.
            IDESkipPackagePluginFingerprintValidatation = true;
            IDESkipPackagePluginFingerprintValidation = true;
          };
        };
      })
    ]
  );
}
