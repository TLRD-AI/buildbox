{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.devEnv;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
in
{
  options.buildbox.devEnv = {
    enable = lib.mkEnableOption "Buildbox baseline CLI tools, shells, direnv/nix-direnv, tmux and CI helpers";

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional user-profile packages to install alongside the baseline CLI tools.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages =
      with pkgs;
      [
        ripgrep
        fd
        jq
        gh
        git
        btop
        # ci-build-lock & friends for every user, so interactive builds and
        # runner jobs share the same machine-wide mutex.
        ci-tools
      ]
      ++ cfg.extraPackages;

    home.sessionPath = [ "$HOME/.local/bin" ];

    home.sessionVariables = {
      CI_BUILD_LOCK_FILE = pkgs.ci-tools.defaultLockFile;
      PUB_CACHE = "$HOME/.cache/pub-cache";
    }
    // lib.optionalAttrs isDarwin {
      LANG = "en_US.UTF-8";
      LC_ALL = "en_US.UTF-8";
    };

    programs.direnv = {
      enable = true;
      nix-direnv.enable = true;
      enableZshIntegration = true;
    };

    programs.zsh = {
      enable = isDarwin;
      enableCompletion = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
    };

    # Fedora's stock ~/.bashrc sources ~/.bashrc.d/*, so Home Manager owns one
    # drop-in instead of the whole ~/.bashrc (which would drop /etc/bashrc).
    home.file.".bashrc.d/99-buildbox-env.sh" = lib.mkIf isLinux {
      text = ''
        # Managed by Home Manager (buildbox.devEnv). Do not edit.
        if [ -r "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh" ]; then
          . "${config.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"
        fi
        if [ -z "''${DJANGO_TEST_PARALLEL:-}" ]; then
          DJANGO_TEST_PARALLEL="$(nproc 2>/dev/null || echo 8)"
          export DJANGO_TEST_PARALLEL
        fi
        # Route Docker-compatible CLIs to rootless Podman when its socket is active
        if [ -z "''${DOCKER_HOST:-}" ] && [ -S "/run/user/$(id -u)/podman/podman.sock" ]; then
          export DOCKER_HOST="unix:///run/user/$(id -u)/podman/podman.sock"
        fi
        case "$-" in
          *i*) eval "$(${lib.getExe config.programs.direnv.package} hook bash)" ;;
        esac
      '';
    };

    programs.tmux = {
      enable = true;
      extraConfig = builtins.readFile ./tmux.conf;
    };
  };
}
