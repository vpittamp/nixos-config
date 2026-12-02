# T3 Code - open-source desktop app for coding agents (pingdotgg/t3code)
# Electron app shipped as a self-contained AppImage. Wraps the upstream v0.1.13
# release directly (our locked nixpkgs carries 0.0.25) with libsecret (keyring)
# and cloudflared (T3 Connect remote tunnels) in the FHS runtime environment.
#
# Under Sway with NIXOS_OZONE_WL=1, Electron runs natively on Wayland with
# app_id / StartupWMClass "com.t3tools.T3Code".
{ lib, stdenv, fetchurl, appimageTools, libsecret, cloudflared }:

let
  pname = "t3code";
  version = "0.1.13";

  src = fetchurl (
    if stdenv.hostPlatform.isx86_64 then {
      url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/T3-Code-x86_64.AppImage";
      hash = "sha512-wrZmve8x+ryacFIdCezEOj4o/rCWg3D6YAYi0WPFj+cSZRZsT0i7wBfNk6F5ImCWtvOnjjRIo3E12FQdUqUk3Q==";
    } else if stdenv.hostPlatform.isAarch64 then {
      url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/T3-Code-arm64.AppImage";
      hash = "sha512-KS23Eya8lKAd9kinan7joUpXfAym+4TOxSr4DxjJQr5CiTK/xznmEvdKZNFJzeo/pc9+59osX4voO/sulB37Xg==";
    } else throw "Unsupported platform for t3code: ${stdenv.hostPlatform.system}"
  );

  appimageContents = appimageTools.extractType2 { inherit pname version src; };
in
if stdenv.hostPlatform.isLinux then
  appimageTools.wrapType2 {
    inherit pname version src;

    extraPkgs = pkgs: [
      libsecret
      cloudflared
    ];

    extraInstallCommands = ''
      # Install desktop file from AppImage contents, routing Exec to the wrapped
      # binary while keeping StartupWMClass and t3code:// scheme handlers intact.
      install -m 444 -D "${appimageContents}/t3code.desktop" \
        "$out/share/applications/${pname}.desktop"
      substituteInPlace "$out/share/applications/${pname}.desktop" \
        --replace-quiet 'Exec=AppRun %U' "Exec=$out/bin/${pname} %U" \
        --replace-quiet 'Exec=AppRun' "Exec=$out/bin/${pname}"

      # Install hicolor icon so launchers and desktop panels resolve Icon=t3code.
      install -m 444 -D "${appimageContents}/usr/share/icons/hicolor/512x512/apps/t3code.png" \
        "$out/share/icons/hicolor/512x512/apps/${pname}.png"

      # Provide nixpkgs-compatible t3code-desktop alias alongside t3code.
      ln -s "${pname}" "$out/bin/t3code-desktop"
    '';

    meta = with lib; {
      description = "Open-source desktop app for coding agents (Claude Code, Codex, Cursor)";
      homepage = "https://t3.codes";
      changelog = "https://github.com/pingdotgg/t3code/releases/tag/v${version}";
      downloadPage = "https://github.com/pingdotgg/t3code/releases";
      license = licenses.mit;
      sourceProvenance = with sourceTypes; [ binaryNativeCode ];
      platforms = [ "x86_64-linux" "aarch64-linux" ];
      mainProgram = pname;
    };
  }
else
  throw "t3code is only available on Linux (x86_64 and aarch64)"
