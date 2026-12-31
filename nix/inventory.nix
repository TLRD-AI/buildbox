# ==============================================================================
# Buildbox — machine inventory (the ONLY place usernames / hostnames live)
# ==============================================================================
# Everything in flake.nix is generated from this file, so adapting the template
# to another person or machine means editing these attrsets and nothing else.
#
# Self-hosted GitHub Actions runners are declared per machine under `runners`.
# Each entry becomes a systemd user service (Fedora) or an Aqua LaunchAgent
# (macOS) for the non-admin `ciUser`, or for another user named with `user`.
# Registration secrets are NEVER put here:
# `tokenFile` points at a chmod-600 file on the machine (see docs/ci-runners.md).
#
#   runners.my-app = {
#     url = "https://github.com/<owner>/<repo>";
#     labels = [ "xcode" "m1-8gb" ];
#     # tokenFile defaults to ~/.config/buildbox/runners/<name>.token
#   };
# ==============================================================================
{
  fedora = {
    hostname = "fedora-kinoite";
    system = "x86_64-linux";
    user = "bmw";
    ciUser = "ci";
    # "desktop" keeps an interactive KDE session snappy; "build" switches the host
    # to throughput-performance TuneD, EPP=performance and disables autogrouping.
    workload = "desktop";
    # Claude Desktop via Home Manager for `user` (plan 6), plus what Cowork VMs need.
    claudeDesktop = true;
    kernelModules = [ "vhost_vsock" ];
    kvmUsers = [ "bmw" ];
    # Logitech keyboards/mice/receivers: Solaar for `user` plus its hidraw udev rule.
    logitech = true;
    # Pangolin machine client as a root system service at boot (host/README.md).
    pangolinClient = true;
    # Nix starts store GC below nixMinFree and stops at nixMaxFree. The module
    # defaults (10G / 40G) are above what this /home has free, so every
    # `nix develop` in CI ran a GC pass. Raise these again once there is room.
    nixMinFree = "4G";
    nixMaxFree = "12G";
    # One systemd slice holds every runner below, so 3 runners share the limits
    # that 1 runner had: CI as a whole still loses to the desktop.
    runnerSlice = {
      MemoryHigh = "10G";
      MemoryMax = "14G";
      CPUWeight = 50;
      IOWeight = 50;
    };
    runners =
      let
        # Org runner for PRIVATE TLRD-AI repos only (plan 7): keep "Allow public
        # repositories" off on the Default runner group. Runs as the desktop user so
        # jobs share its Nix profile and rootless Podman.
        tlrdRunner = {
          user = "bmw";
          url = "https://github.com/TLRD-AI";
          labels = [
            "kinoite"
            "nix"
          ];
          runnerGroup = "Default";
          cleanWorkOnStart = false;
          workRetentionDays = 14;
          extraEnvironment = {
            DOCKER_HOST = "unix://%t/podman/podman.sock";
            DOCKER_BUILDKIT = "0";
            COMPOSE_BAKE = "false";
          };
          serviceConfig.Nice = 10;
        };
      in
      {
        # Paths match the plan-7 layout so the existing registration is adopted
        # without a new token.
        fedora-kinoite = tlrdRunner // {
          name = "fedora-kinoite";
          tokenFile = "/home/bmw/.config/github-runner/registration-token";
          stateDir = "/home/bmw/.local/share/github-runner";
          workDir = "/home/bmw/.cache/github-runner/_work";
        };
        # Extra instances so a workflow's jobs run in parallel. Each needs its own
        # one-time registration token in ~/.config/buildbox/runners/<name>.token.
        fedora-kinoite-2 = tlrdRunner // {
          name = "fedora-kinoite-2";
          stateDir = "/home/bmw/.local/share/github-runner-2";
          workDir = "/home/bmw/.cache/github-runner-2/_work";
        };
        fedora-kinoite-3 = tlrdRunner // {
          name = "fedora-kinoite-3";
          stateDir = "/home/bmw/.local/share/github-runner-3";
          workDir = "/home/bmw/.cache/github-runner-3/_work";
        };
      };
  };

  mac = {
    hostname = "mac-mini";
    system = "aarch64-darwin";
    user = "bmw";
    ciUser = "ci";
    runners = { };
  };
}
