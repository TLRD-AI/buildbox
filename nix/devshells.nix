{ pkgs }:

let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) isLinux isDarwin;

  # On macOS use mkShellNoCC so Nix does not inject its clang-wrapper,
  # DEVELOPER_DIR or SDKROOT over /Applications/Xcode.app.
  mkDevShell = if isLinux then pkgs.mkShell else pkgs.mkShellNoCC;

  # C libraries that Python wheels dlopen at runtime (WeasyPrint -> pango/cairo,
  # psycopg -> libpq, ...).
  nativeLibs =
    with pkgs;
    [
      pango
      cairo
      gdk-pixbuf
      harfbuzz
      fontconfig
      glib
      libffi
      openssl
      zlib
      libjpeg
      postgresql.lib
    ]
    ++ lib.optionals isLinux [
      # Prebuilt manylinux wheels frequently link against libstdc++.so.6
      stdenv.cc.cc.lib
    ];
  nativeLibPath = lib.makeLibraryPath nativeLibs;
  loaderVar = if isDarwin then "DYLD_FALLBACK_LIBRARY_PATH" else "LD_LIBRARY_PATH";

  # The library path is scoped to Python entry points ONLY. Exporting it for the
  # whole shell made every host binary started from it (Fedora's git, ssh, curl,
  # podman, flatpak-spawn) load Nix's openssl/glib/libstdc++ first. Child
  # processes of python/uv (pytest, manage.py, uv run ...) still inherit it.
  # Note: run venv tools through `uv run ...` / `python -m ...`; calling
  # .venv/bin/python directly bypasses these wrappers.
  python = pkgs.python315;
  wrapWithNativeLibs =
    name: drv: bins:
    pkgs.symlinkJoin {
      name = "${name}-with-native-libs";
      paths = [ drv ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = lib.concatMapStrings (bin: ''
        if [ -e "$out/bin/${bin}" ]; then
          wrapProgram "$out/bin/${bin}" --prefix ${loaderVar} : ${nativeLibPath}
        fi
      '') bins;
    };
  pythonWrapped = wrapWithNativeLibs "python" python [
    "python"
    "python3"
    "python3.15"
  ];
  uvWrapped = wrapWithNativeLibs "uv" pkgs.uv [
    "uv"
    "uvx"
  ];

  # Linux: wrap nixpkgs Chromium so non-NixOS GPU hosts (Fedora Atomic + NVIDIA)
  # expose ONLY host NVIDIA GL/EGL vendor libraries, and GPU-less CI falls back
  # to SwiftShader.
  buildboxChromium = pkgs.writeShellScriptBin "chromium" ''
    set -euo pipefail
    real_chromium="${pkgs.chromium}/bin/chromium"

    # NixOS hosts already expose drivers at /run/opengl-driver/lib
    if [ -e /run/opengl-driver/lib ]; then
      exec "$real_chromium" "$@"
    fi

    force_sw="''${BUILDBOX_CHROME_SOFTWARE_GL:-''${TLRD_CHROME_SOFTWARE_GL:-0}}"

    has_nvidia_egl=0
    nvidia_lib_dir=""
    if [ -r /usr/share/glvnd/egl_vendor.d/10_nvidia.json ]; then
      for dir in /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib; do
        if [ -r "$dir/libEGL_nvidia.so.0" ] && [ -r "$dir/libGLX_nvidia.so.0" ]; then
          has_nvidia_egl=1
          nvidia_lib_dir="$dir"
          break
        fi
      done
    fi

    if [ "$has_nvidia_egl" -eq 1 ] && [ "$force_sw" != "1" ]; then
      # Symlink only NVIDIA GL/EGL libraries into an isolated cache directory so
      # host libc.so.6 / libstdc++ never override Nix's glibc.
      cache_root="''${XDG_CACHE_HOME:-$HOME/.cache}/buildbox-nix-gl"
      mkdir -p "$cache_root"
      target_id="$(readlink -f "$nvidia_lib_dir/libEGL_nvidia.so.0" 2>/dev/null || echo "$nvidia_lib_dir/libEGL_nvidia.so.0")"
      stamp_file="$cache_root/.stamp"
      if [ ! -f "$stamp_file" ] || [ "$(cat "$stamp_file" 2>/dev/null || true)" != "$target_id" ]; then
        for pattern in 'lib*nvidia*.so*' 'libEGL_nvidia*.so*' 'libGLX_nvidia*.so*' 'libGLESv2_nvidia*.so*'; do
          for lib in "$nvidia_lib_dir"/$pattern; do
            [ -e "$lib" ] && ln -sfn "$lib" "$cache_root/"
          done
        done
        printf '%s\n' "$target_id" > "$stamp_file"
      fi
      export __EGL_VENDOR_LIBRARY_FILENAMES="/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
      export __GLX_VENDOR_LIBRARY_NAME="nvidia"
      if [ -r /usr/share/vulkan/icd.d/nvidia_icd.x86_64.json ]; then
        export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/nvidia_icd.x86_64.json"
      elif [ -r /etc/vulkan/icd.d/nvidia_icd.x86_64.json ]; then
        export VK_ICD_FILENAMES="/etc/vulkan/icd.d/nvidia_icd.x86_64.json"
      fi
      export LD_LIBRARY_PATH="$cache_root''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      exec "$real_chromium" "$@"
    fi

    # Headless / container / CI fallback: swap ANGLE GL for SwiftShader when no
    # GPU render node is present or software GL was explicitly requested.
    if [ "$force_sw" = "1" ] || { [ ! -e /dev/nvidia0 ] && ! ls /dev/dri/renderD* >/dev/null 2>&1; }; then
      for arg in "$@"; do
        if [ "$arg" = "--use-angle=gl" ]; then
          exec "$real_chromium" "$@" --use-angle=swiftshader --enable-unsafe-swiftshader
        fi
      done
    fi

    exec "$real_chromium" "$@"
  '';

  commonHook = ''
    # The CPython 3.15 JIT is still experimental: on for local development, off
    # under CI so test results match production. Set PYTHON_JIT to override.
    if [ -n "''${CI:-}" ]; then
      export PYTHON_JIT="''${PYTHON_JIT:-0}"
    else
      export PYTHON_JIT="''${PYTHON_JIT:-1}"
    fi
    export PUPPETEER_SKIP_DOWNLOAD="''${PUPPETEER_SKIP_DOWNLOAD:-1}"
    export PUB_CACHE="''${PUB_CACHE:-$HOME/.cache/pub-cache}"
    # Make uv use the wrapped Nix interpreter instead of downloading its own.
    export UV_PYTHON="${pythonWrapped}/bin/python3"
    export UV_PYTHON_DOWNLOADS=never
    export BUILDBOX_NATIVE_LIB_PATH="${nativeLibPath}"
  '';

  darwinHook = ''
    # Keep Nix's wrapper env out of /Applications/Xcode.app builds.
    unset DEVELOPER_DIR SDKROOT NIX_CFLAGS_COMPILE NIX_LDFLAGS
    # 4 performance cores on 8 GB Apple Silicon Macs
    export FLUTTER_TEST_CONCURRENCY="''${FLUTTER_TEST_CONCURRENCY:-4}"
    # Python multiprocessing fork() after Obj-C runtime init
    export OBJC_DISABLE_INITIALIZE_FORK_SAFETY="''${OBJC_DISABLE_INITIALIZE_FORK_SAFETY:-YES}"
  '';
in
{
  default = mkDevShell {
    packages =
      with pkgs;
      [
        pythonWrapped
        uvWrapped
        nodejs_22
        flutter
        brotli
        gzip
        ripgrep
        fd
        binaryen
        jq
        shellcheck
        ffmpeg
        imagemagick
        optipng
        oxipng
        cloc
        docker-client
        docker-compose
        docker-buildx
      ]
      ++ lib.optionals isLinux [ buildboxChromium ]
      ++ lib.optionals isDarwin [
        bashInteractive
        cocoapods
        fastlane
        xcbeautify
        create-dmg
      ];

    shellHook =
      commonHook
      + lib.optionalString isLinux ''
        export DJANGO_TEST_PARALLEL="''${DJANGO_TEST_PARALLEL:-$(nproc 2>/dev/null || echo 8)}"
        export CHROME_BIN="${buildboxChromium}/bin/chromium"
        # Route the docker CLI to rootless Podman when its socket is active
        if [ -z "''${DOCKER_HOST:-}" ] && [ -S "/run/user/$(id -u)/podman/podman.sock" ]; then
          export DOCKER_HOST="unix:///run/user/$(id -u)/podman/podman.sock"
        fi
        # Rootless Podman's Docker-compat socket builds via Buildah; BuildKit/Bake
        # trip over crun oom_score_adj EACCES and Bake fs entitlements.
        case "''${DOCKER_HOST:-}" in
          *podman/podman.sock*)
            export DOCKER_BUILDKIT="''${DOCKER_BUILDKIT:-0}"
            export COMPOSE_BAKE="''${COMPOSE_BAKE:-false}"
            ;;
        esac
      ''
      + lib.optionalString isDarwin (
        darwinHook
        + ''
          export DJANGO_TEST_PARALLEL="''${DJANGO_TEST_PARALLEL:-4}"
          if [ -z "''${CHROME_BIN:-}" ]; then
            if [ -x "/Applications/Nix Apps/Google Chrome.app/Contents/MacOS/Google Chrome" ]; then
              export CHROME_BIN="/Applications/Nix Apps/Google Chrome.app/Contents/MacOS/Google Chrome"
            else
              export CHROME_BIN="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
            fi
          fi
        ''
      );
  };
}
// lib.optionalAttrs isDarwin {
  # Lean shell for the Mac CI runner (8 GB / 256 GB): no Python, native libs or
  # Docker. Self-hosted Apple workflows must use `nix develop .#apple -c ...`.
  apple = mkDevShell {
    packages = with pkgs; [
      bashInteractive
      flutter
      nodejs_22
      cocoapods
      fastlane
      xcbeautify
      create-dmg
      ripgrep
      fd
      jq
      shellcheck
      ci-tools
    ];
    shellHook = ''
      export PUPPETEER_SKIP_DOWNLOAD="''${PUPPETEER_SKIP_DOWNLOAD:-1}"
      export PUB_CACHE="''${PUB_CACHE:-$HOME/.cache/pub-cache}"
    ''
    + darwinHook;
  };
}
