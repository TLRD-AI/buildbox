# Lints every shell script that is still a standalone file in the repo (scripts
# embedded via writeShellApplication are checked when they build).
{ pkgs, src }:
pkgs.runCommand "buildbox-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
  cd ${src}
  shellcheck -S warning \
    .devcontainer/init-host.sh \
    .devcontainer/post-create.sh \
    host/apply_host_tuning.sh \
    nix/modules/host/switch.sh \
    nix/pkgs/ai-session.sh \
    scripts/check_secrets.sh \
    scripts/verify.sh \
    scripts/git-hooks/pre-commit
  touch $out
''
