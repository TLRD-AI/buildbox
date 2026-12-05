# Anthropic's official Claude Desktop (Linux beta) for non-Debian hosts such as
# Fedora Atomic / Kinoite, without rpm-ostree layering or a distrobox.
#
# The unmodified upstream .deb (pinned by source.json, which mirrors Anthropic's apt
# `Packages` index; bump it with scripts/update-claude-desktop.sh) is unpacked into the
# Nix store and run inside a buildFHSEnv that recreates the Debian paths the app
# expects: /usr/lib/claude-desktop, plus /usr/bin/qemu-system-*, /usr/share/OVMF and
# /usr/bin/virtiofsd for Cowork. Host NVIDIA GL/EGL/Vulkan/GBM user-space libraries
# are exposed through the shared buildbox helper (nix/lib/host-nvidia-gl.nix).
{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  buildFHSEnv,
  writeShellScript,
  writeText,
  runCommandLocal,
  OVMF,
  withCowork ? true,
}:

let
  source = lib.importJSON ./source.json;
  inherit (source) version;
  system = stdenvNoCC.hostPlatform.system;
  pin =
    source.systems.${system}
      or (throw "claude-desktop: unsupported system ${system} (Anthropic ships amd64 and arm64 only)");

  hostNvidiaGl = import ../../lib/host-nvidia-gl.nix;

  meta = {
    description = "Claude Desktop (Chat, Claude Code, Cowork) from Anthropic's official Linux .deb";
    homepage = "https://code.claude.com/docs/en/desktop-linux";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames source.systems;
    mainProgram = "claude-desktop";
  };

  unwrapped = stdenvNoCC.mkDerivation {
    pname = "claude-desktop-unwrapped";
    inherit version meta;

    src = fetchurl {
      url = "${source.repo}/${pin.filename}";
      inherit (pin) sha256;
    };

    nativeBuildInputs = [ dpkg ];

    unpackPhase = ''
      runHook preUnpack
      # `dpkg-deb -x` insists on restoring chrome-sandbox's setuid bit, which the Nix
      # build sandbox forbids; stream the payload through tar and skip that helper.
      mkdir root
      dpkg-deb --fsys-tarfile "$src" \
        | tar -x -C root --no-same-owner --no-same-permissions \
            --exclude=./usr/lib/claude-desktop/chrome-sandbox
      runHook postUnpack
    '';

    # Keep Anthropic's payload byte-for-byte: the FHS env supplies /bin/sh,
    # /lib64/ld-linux-x86-64.so.2 and every shared library, so no patchelf/strip.
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/share"
      cp -a root/usr/lib "$out/lib"
      cp -a root/usr/share/applications root/usr/share/icons root/usr/share/doc "$out/share/"
      ln -s ../lib/claude-desktop/claude-desktop "$out/bin/claude-desktop"
      # chrome-sandbox (setuid helper) was excluded at unpack: it cannot be setuid in
      # /nix/store, and Chromium falls back to its unprivileged user-namespace
      # sandbox, which Fedora permits.
      runHook postInstall
    '';
  };

  # Cowork probes fixed Debian firmware paths (OVMF_CODE_4M.fd, then OVMF_CODE.fd;
  # AAVMF_CODE.fd on arm64). nixpkgs ships the same EDK2 builds under FV/.
  firmwareDebianLayout = runCommandLocal "claude-desktop-firmware-layout" { } ''
    mkdir -p "$out/share/OVMF" "$out/share/AAVMF"
    for f in ${OVMF.fd}/FV/*.fd; do
      case "$(basename "$f")" in
        AAVMF*) ln -s "$f" "$out/share/AAVMF/" ;;
        *) ln -s "$f" "$out/share/OVMF/" ;;
      esac
    done
  '';

  # The FHS /usr/share/fonts is the (empty) Nix tree; layer the host's fonts and
  # fontconfig rules on top, with a private cache so host caches are never touched.
  fontsConf = writeText "claude-desktop-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
      <dir>/.host/usr/share/fonts</dir>
      <dir>/.host/usr/local/share/fonts</dir>
      <dir prefix="xdg">fonts</dir>
      <dir>~/.fonts</dir>
      <cachedir prefix="xdg">fontconfig-claude-desktop</cachedir>
    </fontconfig>
  '';

  launcher = writeShellScript "claude-desktop-launcher" ''
    set -u
    ${hostNvidiaGl}

    export FONTCONFIG_FILE="''${FONTCONFIG_FILE:-${fontsConf}}"

    # Host /usr is ro-bound at /.host/usr (see extraBwrapArgs) so only NVIDIA
    # vendor libraries cross into the sandbox, never host glibc.
    if buildbox_setup_host_nvidia_gl /.host buildbox-claude-desktop-gl; then
      for gbm in /.host/usr/lib64/gbm /.host/usr/lib/x86_64-linux-gnu/gbm /.host/usr/lib/aarch64-linux-gnu/gbm; do
        if [ -d "$gbm" ]; then
          export GBM_BACKENDS_PATH="$gbm"
          break
        fi
      done
    fi

    # Optional per-user Chromium/Electron flags, one per line (mirrors the
    # host/flatpak/com.google.Chrome/chrome-flags.conf convention).
    flags=(--ozone-platform-hint=auto)
    conf="''${XDG_CONFIG_HOME:-$HOME/.config}/claude-desktop-flags.conf"
    if [ -r "$conf" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ""|"#"*) continue ;; esac
        flags+=("$line")
      done < "$conf"
    fi

    exec /usr/lib/claude-desktop/claude-desktop "''${flags[@]}" "$@"
  '';
in
buildFHSEnv {
  pname = "claude-desktop";
  inherit version;

  targetPkgs =
    pkgs:
    (with pkgs; [
      unwrapped

      # Electron / Chromium runtime (mirrors the .deb Depends)
      glib
      gtk3
      gdk-pixbuf
      pango
      cairo
      nss
      nspr
      at-spi2-core
      dbus
      cups
      expat
      libdrm
      libgbm
      mesa
      libglvnd
      vulkan-loader
      libxkbcommon
      libx11
      libxcb
      libxcomposite
      libxcursor
      libxdamage
      libxext
      libxfixes
      libxi
      libxkbfile
      libxrandr
      libxrender
      libxscrnsaver
      libxshmfence
      libxtst
      alsa-lib
      libpulseaudio
      pipewire
      systemd
      util-linux
      libnotify
      libsecret
      libayatana-appindicator
      fontconfig
      freetype
      gsettings-desktop-schemas
      adwaita-icon-theme
      hicolor-icon-theme
      shared-mime-info

      # Tools the app shells out to (.deb Recommends + Claude Code sessions).
      # flatpak-xdg-utils' xdg-open goes through the host OpenURI portal, so
      # sign-in links open in the host default browser (e.g. Flatpak Chrome).
      flatpak-xdg-utils
      bubblewrap
      socat
      openssh
      git
      cacert
      curl
      bashInteractive
      coreutils
      findutils
      gnugrep
      gnused
      gawk
      gnutar
      gzip
      xz
      procps
      which
    ])
    ++ lib.optionals withCowork (
      with pkgs;
      [
        qemu_kvm
        virtiofsd
        firmwareDebianLayout
      ]
    );

  runScript = launcher;

  # Share PID/UTS/IPC namespaces with the host so Electron's single-instance lock
  # (hostname + PID in SingletonLock) lets a `claude://` sign-in callback reach the
  # running window, and so X11 MIT-SHM keeps working.
  unshareUser = false;
  unshareIpc = false;
  unsharePid = false;
  unshareNet = false;
  unshareUts = false;
  unshareCgroup = false;

  extraBwrapArgs = [
    "--ro-bind-try"
    "/usr"
    "/.host/usr"
  ];

  extraInstallCommands = ''
    install -Dm644 ${unwrapped}/share/applications/com.anthropic.Claude.desktop \
      "$out/share/applications/com.anthropic.Claude.desktop"
    substituteInPlace "$out/share/applications/com.anthropic.Claude.desktop" \
      --replace-fail "Exec=claude-desktop" "Exec=$out/bin/claude-desktop"
    mkdir -p "$out/share"
    cp -r ${unwrapped}/share/icons "$out/share/icons"
    install -Dm644 ${unwrapped}/lib/claude-desktop/resources/linux-mime/com.anthropic.Claude.xml \
      "$out/share/mime/packages/com.anthropic.Claude.xml"
  '';

  passthru = { inherit unwrapped; };

  inherit meta;
}
