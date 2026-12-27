{ config, lib, pkgs }:

let
  hasSwaySession =
    pkgs.stdenv.isLinux
    && lib.attrByPath [ "wayland" "windowManager" "sway" "enable" ] false config;
in
rec {
  enableBrowserMcpServers = hasSwaySession;

  chromeDevtoolsBrowserHost = "127.0.0.1";
  chromeDevtoolsBrowserPort = 39222;
  chromeDevtoolsBrowserUrl =
    "http://${chromeDevtoolsBrowserHost}:${toString chromeDevtoolsBrowserPort}";

  chromeBetaWebmcpBrowserHost = "127.0.0.1";
  chromeBetaWebmcpBrowserPort = 39223;
  chromeBetaWebmcpBrowserUrl =
    "http://${chromeBetaWebmcpBrowserHost}:${toString chromeBetaWebmcpBrowserPort}";

  chromeDevtoolsMcpArgs = [
    "-y"
    "chrome-devtools-mcp@latest"
    "--categoryExperimentalWebmcp"
    "--browserUrl"
    chromeDevtoolsBrowserUrl
  ];

  # Attaches to the dedicated persistent Chrome Beta WebMCP profile on
  # 127.0.0.1:39223 (non-default user-data-dir) so assistants connect without
  # Chrome 144+'s repeated --autoConnect remote-debugging approval dialogs.
  # Run `google-chrome-beta-webmcp` to open this profile headed and sign in.
  chromeBetaWebmcpMcpArgs = [
    "-y"
    "chrome-devtools-mcp@latest"
    "--browserUrl"
    chromeBetaWebmcpBrowserUrl
    "--categoryExperimentalWebmcp"
    "--categoryExperimentalThirdParty"
  ];

  sharedBrowserProfilesRoot = "${config.xdg.dataHome}/mcp/browser-profiles";
  chromeDevtoolsProfileDir = "${sharedBrowserProfilesRoot}/chrome-devtools";
  chromeBetaWebmcpProfileDir = "${sharedBrowserProfilesRoot}/chrome-beta-webmcp";

  codexPlaywrightProfileDir = "${config.xdg.dataHome}/codex/browser-profiles/playwright";

  assistantBrowserProfileDirs = [
    chromeDevtoolsProfileDir
    chromeBetaWebmcpProfileDir
    codexPlaywrightProfileDir
  ];

  legacyBrowserProfileDirs = [
    "/tmp/codex-chrome-about-blank"
    "/tmp/agent-browser-profile-"
  ];
}
