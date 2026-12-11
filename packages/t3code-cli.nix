# T3 Code CLI (`t3`) — standalone headless server and web UI for coding agents.
# Shipped by pingdotgg/t3code as a self-contained Node SEA release archive
# (t3 binary + lib/libatomic.so.1 + client/ web assets + node_modules).
#
# Because Node SEA embeds its JS payload in the ELF binary, stripping must stay
# disabled (`dontStrip = true`). `autoPatchelfHook` sets the ELF interpreter and
# rpath to Nix's glibc / libstdc++ without touching the SEA payload, keeping
# `process.execPath` pointed at `$out/libexec/t3/t3` so sibling `node_modules/`
# and `client/` assets resolve cleanly.
{ lib
, stdenv
, fetchurl
, autoPatchelfHook
, makeWrapper
, gnutar
, gzip
, cloudflared
, vulkan-loader
}:

let
  pname = "t3code-cli";
  version = "0.1.13";

  platformMap = {
    "x86_64-linux" = "linux-x64";
    "aarch64-linux" = "linux-arm64";
  };

  platform = platformMap.${stdenv.hostPlatform.system}
    or (throw "Unsupported platform for t3code-cli: ${stdenv.hostPlatform.system}");

  hashes = {
    "linux-x64" = "sha256:64e0f8446d3f618b157d4e5a0a6808ab3c8bf1a1b3e44eab3100e554be05e5d7";
    "linux-arm64" = "sha256:c553c17db07030d032808989427db5022bf04027ebcec2218c69fb1a5fa1377f";
  };

  src = fetchurl {
    url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/t3-${version}-${platform}.tar.gz";
    sha256 = hashes.${platform};
  };
in
stdenv.mkDerivation {
  inherit pname version src;

  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [ gnutar gzip autoPatchelfHook makeWrapper ];
  buildInputs = [ stdenv.cc.cc.lib vulkan-loader ];
  autoPatchelfIgnoreMissingDeps = [
    "libc.musl-x86_64.so.1"
    "libc.musl-aarch64.so.1"
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/libexec/t3" "$out/bin"
    cp -a . "$out/libexec/t3/"

    makeWrapper "$out/libexec/t3/t3" "$out/bin/t3" \
      --prefix PATH : "${lib.makeBinPath [ cloudflared ]}"

    runHook postInstall
  '';

  meta = with lib; {
    description = "T3 Code standalone CLI and headless web server for coding agents";
    homepage = "https://t3.codes";
    changelog = "https://github.com/pingdotgg/t3code/releases/tag/v${version}";
    downloadPage = "https://github.com/pingdotgg/t3code/releases";
    license = licenses.mit;
    sourceProvenance = with sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" "aarch64-linux" ];
    mainProgram = "t3";
  };
}
