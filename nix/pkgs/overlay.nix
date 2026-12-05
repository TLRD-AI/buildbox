# Buildbox overlay: small first-party tools, all shellchecked at build time.
final: prev: {
  ci-tools = final.callPackage ./ci-tools { };

  ai-session = final.writeShellApplication {
    name = "ai-session";
    runtimeInputs = [ final.tmux ];
    # systemd-run / journalctl / systemctl come from the host (Linux only).
    text = builtins.readFile ./ai-session.sh;
  };

  # Unfree: allowed by name in flake.nix (pkgsFor). Linux only.
  claude-desktop = final.callPackage ./claude-desktop { };

  # nixpkgs marks newt broken on Darwin only because its test suite needs
  # network access in the sandbox; the binary itself works. Build it from the
  # same pinned source without tests instead of downloading a release binary.
  fosrl-newt =
    if final.stdenv.hostPlatform.isDarwin then
      prev.fosrl-newt.overrideAttrs (old: {
        doCheck = false;
        meta = old.meta // {
          broken = false;
        };
      })
    else
      prev.fosrl-newt;
}
