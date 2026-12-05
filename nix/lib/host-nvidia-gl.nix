# Shared shell snippet: expose ONLY the host's proprietary NVIDIA GL/EGL/Vulkan
# vendor libraries to a nixpkgs-built (or FHS-wrapped) Chromium/Electron binary on
# non-NixOS hosts such as Fedora Atomic, without leaking host glibc/libstdc++ into
# LD_LIBRARY_PATH.
#
# Defines `buildbox_setup_host_nvidia_gl HOST_ROOT CACHE_NAME`:
#   HOST_ROOT   Where the host's / is visible. "" when running directly on the host;
#               e.g. "/.host" inside a buildFHSEnv sandbox that ro-binds host /usr there.
#   CACHE_NAME  Directory under $XDG_CACHE_HOME holding the isolated symlink farm.
# Returns 0 (and exports __EGL_VENDOR_LIBRARY_FILENAMES, __GLX_VENDOR_LIBRARY_NAME,
# VK_ICD_FILENAMES, LD_LIBRARY_PATH) when NVIDIA user-space libs were found and
# BUILDBOX_CHROME_SOFTWARE_GL/TLRD_CHROME_SOFTWARE_GL != 1; returns 1 otherwise.
''
  buildbox_setup_host_nvidia_gl() {
    local host_root="''${1:-}"
    local cache_name="''${2:-buildbox-nix-gl}"
    local force_sw="''${BUILDBOX_CHROME_SOFTWARE_GL:-''${TLRD_CHROME_SOFTWARE_GL:-0}}"
    local egl_json="$host_root/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
    local nvidia_lib_dir="" dir

    [ "$force_sw" = "1" ] && return 1
    [ -r "$egl_json" ] || return 1

    # Probe standard Linux GLVND vendor locations for NVIDIA user-space libs
    for dir in /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib/aarch64-linux-gnu /usr/lib; do
      if [ -r "$host_root$dir/libEGL_nvidia.so.0" ] && [ -r "$host_root$dir/libGLX_nvidia.so.0" ]; then
        nvidia_lib_dir="$host_root$dir"
        break
      fi
    done
    [ -n "$nvidia_lib_dir" ] || return 1

    # Symlink only NVIDIA GL/EGL libraries into an isolated cache directory so
    # host libc.so.6 / libstdc++ never override the Nix (or FHS) glibc.
    local cache_root="''${XDG_CACHE_HOME:-$HOME/.cache}/$cache_name"
    mkdir -p "$cache_root"
    local target_id stamp_file="$cache_root/.stamp" pattern lib
    target_id="$(readlink -f "$nvidia_lib_dir/libEGL_nvidia.so.0" 2>/dev/null || echo "$nvidia_lib_dir/libEGL_nvidia.so.0")"
    if [ ! -f "$stamp_file" ] || [ "$(cat "$stamp_file" 2>/dev/null || true)" != "$target_id" ]; then
      find "$cache_root" -maxdepth 1 -type l -delete 2>/dev/null || true
      for pattern in 'lib*nvidia*.so*' 'libEGL_nvidia*.so*' 'libGLX_nvidia*.so*' 'libGLESv2_nvidia*.so*'; do
        for lib in "$nvidia_lib_dir"/$pattern; do
          [ -e "$lib" ] && ln -sfn "$lib" "$cache_root/"
        done
      done
      printf '%s\n' "$target_id" > "$stamp_file"
    fi

    export __EGL_VENDOR_LIBRARY_FILENAMES="$egl_json"
    export __GLX_VENDOR_LIBRARY_NAME="nvidia"
    local icd
    for icd in "$host_root/usr/share/vulkan/icd.d/nvidia_icd.x86_64.json" \
               "$host_root/usr/share/vulkan/icd.d/nvidia_icd.json" \
               "$host_root/etc/vulkan/icd.d/nvidia_icd.x86_64.json" \
               "$host_root/etc/vulkan/icd.d/nvidia_icd.json"; do
      if [ -r "$icd" ]; then
        export VK_ICD_FILENAMES="$icd"
        break
      fi
    done
    export LD_LIBRARY_PATH="$cache_root''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    return 0
  }
''
