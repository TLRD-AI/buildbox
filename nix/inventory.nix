# ==============================================================================
# Buildbox — machine inventory (the ONLY place usernames / hostnames live)
# ==============================================================================
# Everything in flake.nix is generated from this file, so adapting the template
# to another person or machine means editing these attrsets and nothing else.
#
# Self-hosted GitHub Actions runners are declared per machine under `runners`.
# Each entry becomes a systemd user service (Fedora) or an Aqua LaunchAgent
# (macOS) for the non-admin `ciUser`. Registration secrets are NEVER put here:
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
    runners = { };
  };

  mac = {
    hostname = "mac-mini";
    system = "aarch64-darwin";
    user = "bmw";
    ciUser = "ci";
    runners = { };
  };
}
