# One switch per user that decides which Buildbox features are on, so a CI user
# never inherits workstation services (tunnel, WebDAV, desktop tweaks) and a
# workstation never runs runners by accident. Every default is mkDefault, so a
# host can still flip individual features.
{ config, lib, ... }:

let
  cfg = config.buildbox;
  isWorkstation = cfg.profile == "workstation";
  isCiRunner = cfg.profile == "ci-runner";
in
{
  options.buildbox.profile = lib.mkOption {
    type = lib.types.enum [
      "none"
      "workstation"
      "ci-runner"
    ];
    default = "none";
    description = ''
      Role of this user account:
      - workstation: interactive dev tools, phone control plane (FileBrowser + Newt), ai-session, desktop tweaks
      - ci-runner: minimal tools, self-hosted GitHub Actions runners, CI helpers and weekly janitor
    '';
  };

  config = {
    buildbox.devEnv.enable = lib.mkDefault (isWorkstation || isCiRunner);
    buildbox.workstation.enable = lib.mkDefault isWorkstation;
    buildbox.services.filebrowserQuantum.enable = lib.mkDefault isWorkstation;
    buildbox.services.pangolinNewt.enable = lib.mkDefault isWorkstation;
    buildbox.ciRunner.enable = lib.mkDefault isCiRunner;
    # A workstation that hosts a runner (enabled explicitly from the inventory) keeps
    # its own Home Manager generations and prunes runner scratch daily.
    buildbox.ciRunner.janitor.collectGarbage = lib.mkDefault isCiRunner;
    buildbox.ciRunner.janitor.schedule = lib.mkDefault (if isWorkstation then "daily" else "Sun 04:00");
  };
}
