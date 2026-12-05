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
    runners = {
      # Org runner for PRIVATE TLRD-AI repos only (plan 7): keep "Allow public
      # repositories" off on the Default runner group. Runs as the desktop user so
      # jobs share its Nix profile and rootless Podman, with cgroup limits so CI
      # loses to the desktop. Paths match the plan-7 layout so the existing
      # registration is adopted without a new token.
      fedora-kinoite = {
        user = "bmw";
        url = "https://github.com/TLRD-AI";
        name = "fedora-kinoite";
        labels = [
          "kinoite"
          "nix"
        ];
        runnerGroup = "Default";
        tokenFile = "/home/bmw/.config/github-runner/registration-token";
        stateDir = "/home/bmw/.local/share/github-runner";
        workDir = "/home/bmw/.cache/github-runner/_work";
        cleanWorkOnStart = false;
        workRetentionDays = 14;
        extraEnvironment = {
          DOCKER_HOST = "unix://%t/podman/podman.sock";
          DOCKER_BUILDKIT = "0";
          COMPOSE_BAKE = "false";
        };
        serviceConfig = {
          Nice = 10;
          CPUWeight = 50;
          IOWeight = 50;
          MemoryHigh = "10G";
          MemoryMax = "14G";
        };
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
