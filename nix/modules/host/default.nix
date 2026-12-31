# ==============================================================================
# Buildbox — declarative Fedora Atomic /etc layer
# ==============================================================================
# The host's /etc drop-ins, Nix daemon settings, CI lock directory, linger and
# TuneD/EPP workload are declared here as options and rendered to one store
# path. `buildbox-host-switch` (nix build .#host-switch) applies that tree
# idempotently: it copies files (so SELinux labels are restored, not inherited
# from /nix/store), removes files that left the config, backs up anything it
# would overwrite, records /etc/.git snapshots before and after, and can roll
# everything back.
#
# Why not numtide/system-manager? It symlinks /etc into /nix/store and does not
# support SELinux yet (its docs suggest `setenforce 0` on Fedora), which is not
# acceptable on an enforcing Fedora Atomic CI host. Revisit once
# https://github.com/numtide/system-manager/issues/115 is resolved.
#
# Bootstrap files that must exist BEFORE Nix does (ostree prepare-root.conf and
# nix-mkdir.service) stay in host/etc and are installed by plan 1.
# ==============================================================================
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.host;
  isBuild = cfg.workload == "build";

  sysctlText = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (k: v: "${k} = ${toString v}") cfg.sysctl
  );

  fileType = lib.types.submodule {
    options = {
      text = lib.mkOption { type = lib.types.lines; };
      mode = lib.mkOption {
        type = lib.types.str;
        default = "0644";
      };
    };
  };

  nvidiaCdiUnit = ''
    [Unit]
    Description=Generate NVIDIA CDI spec for rootless Podman (Buildbox)
    ConditionPathExists=/dev/nvidiactl
    After=systemd-modules-load.service nvidia-persistenced.service

    [Service]
    Type=oneshot
    # SELinux: init_t may not execute /nix/store files (default_t), so the unit
    # starts the host shell, which runs as unconfined_service_t, and that execs nvidia-ctk.
    ExecStart=/usr/bin/sh -c 'exec ${pkgs.nvidia-container-toolkit}/bin/nvidia-ctk cdi generate --nvidia-cdi-hook-path=${pkgs.nvidia-container-toolkit}/bin/nvidia-ctk --output=/etc/cdi/nvidia.yaml' 

    [Install]
    WantedBy=multi-user.target
  '';

  # Pangolin machine client (olm) as a root system service, so the host joins the
  # Pangolin network at boot without the desktop app or a login. Credentials come
  # from a root-only env file (PANGOLIN_CLIENT_ID/SECRET/ENDPOINT), never the
  # command line, so they don't show up in `ps`. The binary is the root-owned,
  # immutable Nix store copy, not a user-writable ~/.local/bin one.
  pangolinClientUnit = ''
    [Unit]
    Description=Pangolin machine client (Buildbox)
    Wants=network-online.target
    After=network-online.target
    ConditionPathExists=${cfg.pangolinClient.envFile}

    [Service]
    Type=simple
    # Same shape as the unit `pangolin service install client` writes upstream.
    User=root
    UMask=0077
    PrivateTmp=true
    EnvironmentFile=${cfg.pangolinClient.envFile}
    # SELinux: init_t may not execute /nix/store files (default_t), so start
    # through the host shell, as buildbox-nvidia-cdi does.
    ExecStart=/usr/bin/sh -c 'exec ${pkgs.pangolin-cli}/bin/pangolin up client --attach ${lib.escapeShellArgs cfg.pangolinClient.extraArgs}'
    Restart=always
    RestartSec=5

    [Install]
    WantedBy=multi-user.target
  '';

  files = lib.filterAttrs (_: f: f != null) cfg.files;

  etcTree = pkgs.runCommand "buildbox-host-etc" { } (
    ''
      mkdir -p "$out/etc"
      : > "$out/manifest"
    ''
    + lib.concatStrings (
      lib.mapAttrsToList (path: f: ''
        install -D -m ${f.mode} ${pkgs.writeText (baseNameOf path) f.text} "$out/etc/${path}"
        printf '%s\t%s\n' ${f.mode} ${lib.escapeShellArg path} >> "$out/manifest"
      '') files
    )
    + ''
      sort -k2 -o "$out/manifest" "$out/manifest"
      cat > "$out/settings" <<'EOF'
      TUNED_PROFILE=${lib.escapeShellArg cfg.tuned.profile}
      EPP=${lib.escapeShellArg cfg.cpu.epp}
      LINGER_USERS=${lib.escapeShellArg (lib.concatStringsSep " " cfg.lingerUsers)}
      KVM_USERS=${lib.escapeShellArg (lib.concatStringsSep " " cfg.kvmUsers)}
      KERNEL_MODULES=${lib.escapeShellArg (lib.concatStringsSep " " cfg.kernelModules)}
      NVIDIA_CDI=${lib.boolToString cfg.nvidiaCdi.enable}
      PANGOLIN_CLIENT=${lib.boolToString cfg.pangolinClient.enable}
      PANGOLIN_CLIENT_ENV=${lib.escapeShellArg cfg.pangolinClient.envFile}
      PANGOLIN_CLIENT_CREDS_USER=${lib.escapeShellArg (toString cfg.pangolinClient.credentialsFromUser)}
      LEGACY_PATHS=${lib.escapeShellArg (lib.concatStringsSep " " cfg.legacyPaths)}
      EOF
    ''
  );
in
{
  options.buildbox.host = {
    workload = lib.mkOption {
      type = lib.types.enum [
        "desktop"
        "build"
      ];
      default = "desktop";
      description = ''
        desktop: responsive interactive session (TuneD desktop, EPP balance_performance, autogroup on).
        build: dedicated/headless CI throughput (TuneD throughput-performance, EPP performance, autogroup off).
      '';
    };

    sysctl = lib.mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.int lib.types.str);
      description = "Kernel parameters written to /etc/sysctl.d/99-buildbox.conf.";
    };

    zram = {
      sizeExpression = lib.mkOption {
        type = lib.types.str;
        default = "min(ram / 2, 16384)";
      };
      algorithm = lib.mkOption {
        type = lib.types.str;
        default = "zstd";
      };
    };

    journald.systemMaxUse = lib.mkOption {
      type = lib.types.str;
      default = "250M";
    };

    ssh = {
      clientAliveInterval = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = 30;
        description = "sshd ClientAliveInterval in seconds: probe idle clients so sessions over Pangolin/NAT stay up. null leaves sshd's default.";
      };
      clientAliveCountMax = lib.mkOption {
        type = lib.types.ints.positive;
        default = 4;
        description = "sshd ClientAliveCountMax: unanswered probes before sshd drops a client (interval x count = about 2 min by default).";
      };
    };

    coredump.maxUse = lib.mkOption {
      type = lib.types.str;
      default = "256M";
    };

    cpu.epp = lib.mkOption {
      type = lib.types.str;
      default = if isBuild then "performance" else "balance_performance";
      description = "amd-pstate-epp energy_performance_preference (no-op on other CPUs).";
    };

    tuned.profile = lib.mkOption {
      type = lib.types.str;
      default = if isBuild then "throughput-performance" else "desktop";
    };

    lingerUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Users whose systemd --user services (e.g. CI runners) keep running without a login.";
    };

    nix = {
      trustedUsers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "root" ];
        description = "Nix trusted-users. CI users must NOT be listed (they could disable signature checks).";
      };
      minFree = lib.mkOption {
        type = lib.types.str;
        default = "10G";
        description = "Start automatic store GC when free space drops below this.";
      };
      maxFree = lib.mkOption {
        type = lib.types.str;
        default = "40G";
        description = "Stop automatic store GC once this much space is free.";
      };
      extraConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
      };
    };

    kernelModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "vhost_vsock" ];
      description = "Kernel modules to load at boot (modules-load.d) and right away on switch.";
    };

    kvmUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Users added to the `kvm` group (Claude Desktop Cowork VMs). Fedora Atomic keeps
        system groups in /usr/lib/group, which usermod cannot edit, so switch first
        copies the `kvm` entry into /etc/group. Membership is additive and is not
        removed when a user leaves this list.
      '';
    };

    logitech.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Let the logged-in desktop user configure Logitech devices (hidraw access for Solaar).";
    };

    nvidiaCdi.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Regenerate /etc/cdi/nvidia.yaml at every boot (no-op without an NVIDIA GPU).";
    };

    pangolinClient = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Run the Pangolin machine client (`pangolin up client`) as a system service at boot.";
      };
      envFile = lib.mkOption {
        type = lib.types.str;
        default = "/etc/pangolin/client.env";
        description = "Root-owned chmod 600 env file with PANGOLIN_CLIENT_ID, PANGOLIN_CLIENT_SECRET and PANGOLIN_ENDPOINT (no PANGOLIN_ORG for a machine client). Never in the Nix store or git.";
      };
      credentialsFromUser = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "If set, buildbox-host-switch installs envFile from this user's chmod 600 ~/.config/pangolin/client.env (a machine client's credentials, next to newt.env). If null, create envFile by hand.";
      };
      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Extra flags for `pangolin up client --attach`.";
      };
    };

    files = lib.mkOption {
      type = lib.types.attrsOf (lib.types.nullOr fileType);
      default = { };
      description = "Files under /etc managed by buildbox-host-switch (path relative to /etc). Set to null to drop a default.";
    };

    legacyPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "sysctl.d/99-tlrd-buildbox.conf"
        "systemd/zram-generator.conf.d/99-tlrd.conf"
        "udev/rules.d/99-tlrd-amd-pstate.rules"
        "modules-load.d/99-buildbox-vhost-vsock.conf"
      ];
      description = "Files from older, imperative Buildbox versions that switch deletes.";
    };
  };

  options.build = {
    etc = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
    };
    switch = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
    };
  };

  config = {
    buildbox.host.sysctl = {
      # inotify headroom for IDEs, language servers, hot reload and parallel agents
      "fs.inotify.max_user_instances" = lib.mkDefault 8192;
      "fs.inotify.max_user_watches" = lib.mkDefault 1048576;
      # zram-optimised VM behaviour (paired with zstd zram swap)
      "vm.swappiness" = lib.mkDefault 100;
      "vm.page-cluster" = lib.mkDefault 0;
      "vm.vfs_cache_pressure" = lib.mkDefault 50;
      "vm.dirty_background_ratio" = lib.mkDefault 5;
      "vm.dirty_ratio" = lib.mkDefault 15;
      # Autogrouping keeps a desktop responsive under background builds; a
      # dedicated CI host wants raw throughput instead.
      "kernel.sched_autogroup_enabled" = lib.mkDefault (if isBuild then 0 else 1);
    };

    buildbox.host.files = lib.mapAttrs (_: lib.mkDefault) {
      "sysctl.d/99-buildbox.conf".text = ''
        # Managed by Buildbox (nix/modules/host). Do not edit; change the flake.
        ${sysctlText}
      '';
      "systemd/zram-generator.conf.d/99-buildbox-zram.conf".text = ''
        [zram0]
        zram-size = ${cfg.zram.sizeExpression}
        compression-algorithm = ${cfg.zram.algorithm}
      '';
      "systemd/journald.conf.d/99-buildbox-journal.conf".text = ''
        [Journal]
        SystemMaxUse=${cfg.journald.systemMaxUse}
      '';
      "systemd/coredump.conf.d/99-buildbox-coredump.conf".text = ''
        [Coredump]
        MaxUse=${cfg.coredump.maxUse}
      '';
      "udev/rules.d/99-amd-pstate-epp.rules".text = ''
        SUBSYSTEM=="cpu", KERNEL=="cpu[0-9]*", ATTR{cpufreq/energy_performance_preference}="${cfg.cpu.epp}"
      '';
      # Solaar's own rule without its /dev/uinput grant (only needed for key-remapping
      # rules). uaccess must be tagged before systemd's 73-seat-late.rules.
      "udev/rules.d/42-buildbox-logitech.rules" =
        if cfg.logitech.enable then
          {
            text = ''
              # Managed by Buildbox (nix/modules/host). Do not edit; change the flake.
              ACTION!="remove", SUBSYSTEM=="hidraw", ATTRS{idVendor}=="046d", TAG+="uaccess"
              ACTION!="remove", SUBSYSTEM=="hidraw", KERNELS=="0005:046D:*", TAG+="uaccess"
            '';
          }
        else
          null;
      # Machine-wide build mutex shared by interactive users and CI runners (ci-build-lock)
      "tmpfiles.d/buildbox.conf".text = ''
        d /run/buildbox-ci-lock 1777 root root -
      '';
      # Determinate Nix keeps nix.conf for itself and includes this file.
      "nix/nix.custom.conf".text = ''
        # Managed by Buildbox (nix/modules/host). Do not edit; change the flake.
        trusted-users = ${lib.concatStringsSep " " cfg.nix.trustedUsers}
        min-free = ${cfg.nix.minFree}
        max-free = ${cfg.nix.maxFree}
        ${cfg.nix.extraConfig}
      '';
      # Before Fedora's 50-redhat.conf, since the first value sshd reads wins.
      "ssh/sshd_config.d/40-buildbox-keepalive.conf" =
        if cfg.ssh.clientAliveInterval == null then
          null
        else
          {
            text = ''
              # Managed by Buildbox (nix/modules/host). Do not edit; change the flake.
              ClientAliveInterval ${toString cfg.ssh.clientAliveInterval}
              ClientAliveCountMax ${toString cfg.ssh.clientAliveCountMax}
            '';
          };
      "modules-load.d/99-buildbox.conf" =
        if cfg.kernelModules == [ ] then
          null
        else
          {
            text = ''
              # Managed by Buildbox (nix/modules/host). Do not edit; change the flake.
              ${lib.concatStringsSep "\n" cfg.kernelModules}
            '';
          };
      "systemd/system/buildbox-nvidia-cdi.service" =
        if cfg.nvidiaCdi.enable then { text = nvidiaCdiUnit; } else null;
      "systemd/system/buildbox-pangolin-client.service" =
        if cfg.pangolinClient.enable then { text = pangolinClientUnit; } else null;
    };

    build.etc = etcTree;
    build.switch = pkgs.writeShellApplication {
      name = "buildbox-host-switch";
      runtimeInputs = with pkgs; [
        coreutils
        diffutils
        findutils
        gnugrep
        git
      ];
      text = ''
        TREE=${etcTree}
      ''
      + builtins.readFile ./switch.sh;
    };
  };
}
