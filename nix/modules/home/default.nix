{ ... }:
{
  imports = [
    ./profile.nix
    ./dev-env.nix
    ./workstation.nix
    ./filebrowser-quantum.nix
    ./pangolin-newt.nix
    ./ci-runner.nix
  ];
}
