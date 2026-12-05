# Interactive-workstation extras that a CI user must never get.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.workstation;
  inherit (pkgs.stdenv.hostPlatform) isLinux;
in
{
  options.buildbox.workstation = {
    enable = lib.mkEnableOption "Buildbox workstation extras (ai-session, desktop browser flags)";

    chromeFlatpakFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "--ozone-platform-hint=auto"
        "--enable-gpu-rasterization"
        "--enable-features=AcceleratedVideoDecodeLinuxGL,VaapiOnNvidiaGPUs,VaapiIgnoreDriverChecks"
      ];
      description = "Flags written to the Google Chrome Flatpak's chrome-flags.conf (Linux only).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Persistent tmux / systemd-run AI sessions, reachable from a phone over SSH.
    home.packages = [ pkgs.ai-session ];

    home.file.".var/app/com.google.Chrome/config/chrome-flags.conf" =
      lib.mkIf (isLinux && cfg.chromeFlatpakFlags != [ ])
        {
          text = lib.concatStringsSep "\n" cfg.chromeFlatpakFlags + "\n";
        };
  };
}
