{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  version = "1.20.1";

  sources = {
    "aarch64-darwin" = {
      asset = "newt_darwin_arm64";
      hash = "sha256-t4tN9UY49screyzu+EwD7mZZGUp6i531PF8dWMG6P5E=";
    };
    "x86_64-linux" = {
      asset = "newt_linux_amd64";
      hash = "sha256-rFVWhE76ODCLVMR0wrucUS6hOhxYTQ7h/J17b+4B3bs=";
    };
    "aarch64-linux" = {
      asset = "newt_linux_arm64";
      hash = "sha256-ag58V3Xkz6FmjlVO8hN3IlM/1wRsK+VJXn0BBVxh9rU=";
    };
  };

  platform = stdenvNoCC.hostPlatform.system;
  source =
    sources.${platform}
      or (throw "fosrl-newt: unsupported system ${platform}");
in
stdenvNoCC.mkDerivation {
  pname = "fosrl-newt";
  inherit version;

  src = fetchurl {
    url = "https://github.com/fosrl/newt/releases/download/${version}/${source.asset}";
    inherit (source) hash;
  };

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    install -m755 "$src" "$out/bin/newt"
    runHook postInstall
  '';

  meta = {
    description = "Pangolin Newt site connector (userspace WireGuard tunnel)";
    homepage = "https://github.com/fosrl/newt";
    license = lib.licenses.asl20;
    mainProgram = "newt";
    platforms = builtins.attrNames sources;
  };
}
