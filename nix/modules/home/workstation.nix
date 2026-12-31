# Interactive-workstation extras that a CI user must never get.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.workstation;
  inherit (pkgs.stdenv.hostPlatform) isLinux;
in
{
  options.buildbox.workstation = {
    enable = lib.mkEnableOption "Buildbox workstation extras (ai-session, desktop browser flags)";

    chromeFlatpakFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "--ozone-platform-hint=auto"
        "--enable-gpu-rasterization"
        "--enable-features=AcceleratedVideoDecodeLinuxGL,VaapiOnNvidiaGPUs,VaapiIgnoreDriverChecks"
      ];
      description = "Flags written to the Google Chrome Flatpak's chrome-flags.conf (Linux only).";
    };

    claudeDesktop = {
      enable = lib.mkEnableOption "Claude Desktop (Anthropic's official .deb in a pinned buildFHSEnv, Linux only; see docs/plans/plan-6-claude-desktop.md)";
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.claude-desktop;
        defaultText = lib.literalExpression "pkgs.claude-desktop";
      };
    };

    logitech.enable = lib.mkEnableOption "Solaar for Logitech devices, started hidden in the tray at login (Linux only; needs buildbox.host.logitech for device access)";
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # Persistent tmux / systemd-run AI sessions, reachable from a phone over SSH.
        home.packages = [ pkgs.ai-session ];

        home.file.".var/app/com.google.Chrome/config/chrome-flags.conf" =
          lib.mkIf (isLinux && cfg.chromeFlatpakFlags != [ ])
            {
              text = lib.concatStringsSep "\n" cfg.chromeFlatpakFlags + "\n";
            };
      }

      # Solaar has to keep running: it re-applies settings the device forgets
      # (e.g. software-controlled lighting) whenever the device reconnects.
      (lib.mkIf (isLinux && cfg.logitech.enable) {
        home.packages = [ pkgs.solaar ];
        xdg.configFile."autostart/solaar.desktop".text = ''
          [Desktop Entry]
          Type=Application
          Name=Solaar
          Icon=solaar
          Exec=${config.home.profileDirectory}/bin/solaar --window=hide
        '';
      })

      (lib.mkIf (isLinux && cfg.claudeDesktop.enable) {
        home.packages = [ cfg.claudeDesktop.package ];

        # Long-running GLib processes (xdg-desktop-portal launches claude:// for Flatpak
        # browsers) watch ~/.nix-profile/share/applications through the profile symlink
        # and miss entries from later generations. Shadow the entry in
        # ~/.local/share/applications with Exec on the generation-stable profile path.
        xdg.dataFile."applications/com.anthropic.Claude.desktop".source =
          pkgs.runCommandLocal "com.anthropic.Claude.desktop" { }
            ''
              sed -E 's#^Exec=[^ ]*/bin/claude-desktop#Exec=${config.home.profileDirectory}/bin/claude-desktop#' \
                ${cfg.claudeDesktop.package}/share/applications/com.anthropic.Claude.desktop > "$out"
            '';
        # .mcpb / .dxt / .skill
        xdg.dataFile."mime/packages/com.anthropic.Claude.xml".source =
          "${cfg.claudeDesktop.package}/share/mime/packages/com.anthropic.Claude.xml";

        # Route claude:// (sign-in) to the app. mimeapps.list stays user-owned, so this
        # sets one key instead of letting Home Manager take over the whole file.
        home.activation.claudeDesktopHandlers = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          apps="${config.xdg.dataHome}/applications"
          run ${pkgs.desktop-file-utils}/bin/update-desktop-database "$apps" || true
          run ${pkgs.shared-mime-info}/bin/update-mime-database "${config.xdg.dataHome}/mime" >/dev/null || true
          if [ -x /usr/bin/kbuildsycoca6 ]; then run /usr/bin/kbuildsycoca6 >/dev/null 2>&1 || true; fi
          run ${pkgs.xdg-utils}/bin/xdg-mime default com.anthropic.Claude.desktop x-scheme-handler/claude || true
          # The portal remembers, per Flatpak app, which handler it last used for a scheme,
          # and that overrides mimeapps.list. Repoint stale claude:// choices.
          if [ -x /usr/bin/flatpak ]; then
            /usr/bin/flatpak permissions desktop-used-apps 2>/dev/null \
              | ${pkgs.gawk}/bin/awk -F'\t' '$2 == "x-scheme-handler/claude" && $4 !~ /^com\.anthropic\.Claude,/ { print $3 }' \
              | while IFS= read -r app_id; do
                  [ -n "$app_id" ] || continue
                  run /usr/bin/flatpak permission-set desktop-used-apps x-scheme-handler/claude "$app_id" com.anthropic.Claude 3 3 || true
                done
          fi
        '';
      })
    ]
  );
}
