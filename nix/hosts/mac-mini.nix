# Interactive bits of the Mac mini that are personal taste, not CI policy.
{ lib, pkgs, ... }:
{
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "google-chrome"
    ];

  system.stateVersion = 5;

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
    dock.autohide = true;
  };
}
