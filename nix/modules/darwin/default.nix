# ==============================================================================
# Buildbox — macOS CI host (nix-darwin)
# ==============================================================================
# Everything plan 5 used to do by hand that is machine state, not a secret:
# power policy, Fast User Switching (keeps the `ci` Aqua session alive), no
# surprise OS updates, the shared build-lock directory, Nix daemon settings and
# the CI helpers. Per-user state (runners, janitor, Xcode defaults) lives in the
# Home Manager `ci-runner` profile for the CI account.
#
# Intentionally NOT declarative: creating the `ci` account itself. nix-darwin
# creates password-less users that cannot log into the Aqua GUI session the
# runner needs, so `sysadminctl -addUser ci ... -password -` stays a one-time
# bootstrap step (docs/ci-runners.md). nix-darwin then only *references* it.
# ==============================================================================
{
  config,
  lib,
  pkgs,
  host,
  ...
}:

let
  cfg = config.buildbox.macHost;
in
{
  options.buildbox.macHost = {
    nix = {
      trustedUsers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "root"
          host.user
        ];
        description = "Nix trusted-users. The CI user must never be listed.";
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
      };
    };
  };

  config = {
    nixpkgs.hostPlatform = host.system;

    # Determinate Nix owns /etc/nix/nix.conf and determinate-nixd; nix-darwin must
    # not manage the daemon. Our settings go into the file nix.conf includes.
    nix.enable = false;
    environment.etc."nix/nix.custom.conf".text = ''
      # Managed by Buildbox (nix-darwin). Do not edit; change the flake.
      trusted-users = ${lib.concatStringsSep " " cfg.nix.trustedUsers}
      ${cfg.nix.extraConfig}
    '';

    system.primaryUser = host.user;
    users.users.${host.user}.home = "/Users/${host.user}";
    # Referenced, not created (see header). Home Manager needs its home path.
    users.users.${host.ciUser}.home = "/Users/${host.ciUser}";

    environment.systemPackages = [
      pkgs.ci-tools
      pkgs.xcodes
      pkgs.aria2 # xcodes --experimental-unxip downloads
    ];

    # --- Unattended CI power policy --------------------------------------------
    power = {
      sleep = {
        computer = "never";
        harddisk = "never";
        display = 10;
      };
      restartAfterPowerFailure = true;
    };
    networking.wakeOnLan.enable = true;

    system.defaults = {
      # Pinned Xcode SDKs must not change under a running build.
      SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;
      CustomSystemPreferences = {
        # Fast User Switching keeps the ci user's Aqua session (runner, keychain,
        # simulators) alive while the admin user is logged in.
        "/Library/Preferences/.GlobalPreferences".MultipleSessionEnabled = true;
        "/Library/Preferences/com.apple.SoftwareUpdate" = {
          AutomaticDownload = false;
          CriticalUpdateInstall = true;
        };
        "/Library/Preferences/com.apple.commerce".AutoUpdate = false;
      };
    };

    system.activationScripts.postActivation.text = ''
      # Machine-wide build mutex shared by the admin user and every runner (ci-build-lock)
      mkdir -p /Users/Shared/ci-lock
      chmod 1777 /Users/Shared/ci-lock
      # Not covered by nix-darwin's power module
      pmset -a powernap 0 standby 0 autorestart 1 >/dev/null
    '';
  };
}
