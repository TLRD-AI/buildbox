{ lib, pkgs, ... }:
{
  buildbox.devEnv.enable = lib.mkDefault pkgs.stdenv.hostPlatform.isDarwin;

  buildbox.services = {
    filebrowserQuantum = {
      enable = true;
      listen = "127.0.0.1";
      port = 8080;
    };

    pangolinNewt = {
      enable = true;
      package = pkgs.callPackage ../pkgs/fosrl-newt.nix { };
    };
  };
}
