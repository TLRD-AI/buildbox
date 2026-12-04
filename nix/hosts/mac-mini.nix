{ lib, pkgs, ... }:
{
  # Determinate Nix owns /etc/nix/nix.conf and determinate-nixd on macOS.
  # Keep nix.enable = false so nix-darwin does not conflict with Determinate Nix.
  nix.enable = false;

  nixpkgs.hostPlatform = "aarch64-darwin";
  nixpkgs.config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [
    "google-chrome"
  ];

  system.stateVersion = 5;
  system.primaryUser = "bmw";

  users.users.bmw = {
    name = "bmw";
    home = "/Users/bmw";
  };

  security.pam.services.sudo_local.touchIdAuth = true;

  environment.systemPackages = with pkgs; [
    google-chrome
    iterm2
    vim
  ];

  homebrew = {
    enable = true;
    casks = [
      "rustdesk"
    ];
  };

  system.defaults = {
    NSGlobalDomain = {
      ApplePressAndHoldEnabled = false;
      InitialKeyRepeat = 15;
      KeyRepeat = 2;
    };
    finder = {
      AppleShowAllExtensions = true;
      ShowPathbar = true;
    };
    dock = {
      autohide = true;
    };
  };
}
