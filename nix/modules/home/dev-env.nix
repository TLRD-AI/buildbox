{ config, lib, pkgs, ... }:

let
  cfg = config.buildbox.devEnv;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
in
{
  options.buildbox.devEnv = {
    enable = lib.mkEnableOption "Buildbox baseline CLI tools, zsh, direnv/nix-direnv, and tmux configuration";

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional user-profile packages to install alongside the baseline CLI tools.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = with pkgs; [
      ripgrep
      fd
      jq
      gh
      git
      btop
    ] ++ cfg.extraPackages;

    home.sessionPath = [
      "$HOME/.local/bin"
    ] ++ lib.optionals isDarwin [
      "/Users/Shared/ci-tools"
    ];

    home.sessionVariables = lib.mkIf isDarwin {
      CI_BUILD_LOCK_FILE = "/Users/Shared/ci-lock/xcode.lock";
    };

    programs.direnv = {
      enable = true;
      nix-direnv.enable = true;
      enableZshIntegration = true;
    };

    programs.zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
    };

    programs.tmux = {
      enable = true;
      extraConfig = builtins.readFile ../../../host/tmux/tmux.conf;
    };
  };
}
