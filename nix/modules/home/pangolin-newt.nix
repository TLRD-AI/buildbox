{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.services.pangolinNewt;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;

  logDir = "${config.home.homeDirectory}/Library/Logs/buildbox";

  # Load credentials at runtime from an untracked env file so secrets never enter /nix/store.
  serviceRunner = pkgs.writeShellScriptBin "pangolin-newt-service" ''
    set -euo pipefail
    env_file="${cfg.envFile}"
    if [ ! -r "$env_file" ]; then
      echo "pangolin-newt: waiting for readable env file at $env_file" >&2
      sleep 60
      exit 0
    fi

    set -a
    # shellcheck disable=SC1090
    . "$env_file"
    set +a

    exec ${lib.getExe cfg.package} ${lib.escapeShellArgs cfg.extraArgs}
  '';
in
{
  options.buildbox.services.pangolinNewt = {
    enable = lib.mkEnableOption "Pangolin Newt site connector (userspace WireGuard tunnel)";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.fosrl-newt;
      defaultText = lib.literalExpression "pkgs.fosrl-newt";
      description = "The Pangolin Newt package to run.";
    };

    envFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.configHome}/pangolin/newt.env";
      description = "Path to the chmod 600 env file containing PANGOLIN_ENDPOINT, NEWT_ID, and NEWT_SECRET.";
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Extra CLI arguments passed to newt.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    home.activation.ensurePangolinDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "${builtins.dirOf cfg.envFile}"
      run chmod 700 "${builtins.dirOf cfg.envFile}"
      ${lib.optionalString isDarwin ''run mkdir -p "${logDir}"''}
    '';

    launchd.agents.pangolin-newt = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = [ "${serviceRunner}/bin/pangolin-newt-service" ];
        RunAtLoad = true;
        KeepAlive = true;
        ProcessType = "Background";
        StandardOutPath = "${logDir}/pangolin-newt.stdout.log";
        StandardErrorPath = "${logDir}/pangolin-newt.stderr.log";
      };
    };

    systemd.user.services.pangolin-newt = lib.mkIf isLinux {
      Unit = {
        Description = "Pangolin Newt Site Connector";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
      };
      Service = {
        ExecStart = "${serviceRunner}/bin/pangolin-newt-service";
        Restart = "always";
        RestartSec = 5;
        NoNewPrivileges = true;
      };
      Install = {
        WantedBy = [ "default.target" ];
      };
    };
  };
}
