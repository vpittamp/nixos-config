{ config, pkgs, lib, ... }:

# Kimi Code CLI (`kimi`) — Nix-managed config surface for the `kimi` package
# (packages/kimi-code.nix, installed via user/packages.nix).
#
# MCP servers for kimi live in ~/.kimi-code/mcp.json (user level); the CLI also
# reads project-level .kimi-code/mcp.json and Claude-style .mcp.json, both of
# which override the user-level entry of the same name.
#
#   - workflow-builder: shared authenticated mcp-remote proxy. WFB_API_KEY owns
#     the workspace principal; WFB_MCP_SESSION_ID is optional explicit lineage.
#   - chrome-devtools / playwright: same stdio servers as codex.nix, gated on a
#     real Sway session via browser-mcp-shared.nix.
#   - kalshi: read-only prediction-markets-mcp (packages/prediction-markets-mcp.nix),
#     store-path binary, no API keys, always enabled.
#   - mlflow is intentionally absent (no longer used).
#
# Agent Skills: kimi scans ~/.agents/skills/ (cross-tool user-level dir), so the
# repo's shared-skills/ are installed there like claude-code.nix does for
# ~/.claude/skills/.
#
# The CLI rewrites mcp.json when the user runs /mcp-config, so the file must
# stay a writable regular file. Follow the antigravity-cli.nix pattern: merge
# the Nix-rendered server entries into the existing file via an activation
# script instead of a home.file symlink.

let
  repoRoot = ../../.;
  workflowBuilderMcp = config.modules.aiAssistants.workflowBuilderMcp;
  contextGraphMcp = config.modules.aiAssistants.contextGraphMcp;
  kiotaMcp = config.modules.aiAssistants.kiotaMcp;
  homeAssistantMcp = config.modules.aiAssistants.homeAssistantMcp;
  fabricMcp = config.modules.aiAssistants.fabricMcp;
  sharedBrowserMcp = import ./browser-mcp-shared.nix { inherit config lib pkgs; };
  enableBrowserMcpServers = sharedBrowserMcp.enableBrowserMcpServers;
  nodeNpx = "${pkgs.nodejs}/bin/npx";
  predictionMarketsMcp = pkgs.callPackage ../../packages/prediction-markets-mcp.nix { };

  sharedSkillsDir = repoRoot + "/shared-skills";
  sharedSkillEntries = if builtins.pathExists sharedSkillsDir then builtins.readDir sharedSkillsDir else {};
  sharedSkillDirs = lib.filterAttrs (_: t: t == "directory" || t == "symlink") sharedSkillEntries;
  sharedSkillHomeFiles = lib.mapAttrs'
    (name: _:
      lib.nameValuePair ".agents/skills/${name}" {
        source = sharedSkillsDir + "/${name}";
        recursive = true;
        force = true;
      }
    )
    sharedSkillDirs;

  # Kimi-specific playwright state (separate from the codex profile so the two
  # CLIs never contend on one Chromium user-data-dir lock).
  kimiMcpStateRoot = "${config.xdg.stateHome}/kimi-code/mcp";
  playwrightProfileDir = "${config.xdg.dataHome}/kimi-code/browser-profiles/playwright";
  playwrightOutputDir = "${kimiMcpStateRoot}/playwright";

  mcpServers =
    lib.optionalAttrs contextGraphMcp.enable {
      "context-graph" = {
        command = "${contextGraphMcp.proxyCommand}";
        args = [];
        startupTimeoutMs = 30000;
        toolTimeoutMs = 120000;
      };
    }
    // lib.optionalAttrs workflowBuilderMcp.enable {
      "workflow-builder" = {
        command = "${workflowBuilderMcp.proxyCommand}";
        args = [];
        startupTimeoutMs = 30000;
        toolTimeoutMs = 300000;
      };
    }
    // lib.optionalAttrs kiotaMcp.enable {
      # Kiota generated-actions MCP — auth-less, tailnet-scoped; kiota
      # generation over a large description can take tens of seconds.
      "kiota" = {
        command = "${kiotaMcp.proxyCommand}";
        args = [];
        startupTimeoutMs = 30000;
        toolTimeoutMs = 300000;
      };
    }
    // lib.optionalAttrs homeAssistantMcp.enable {
      homeassistant = {
        command = "${homeAssistantMcp.proxyCommand}";
        args = [];
        startupTimeoutMs = 30000;
        toolTimeoutMs = 120000;
      };
    }
    // lib.optionalAttrs fabricMcp.enable {
      fabric = {
        command = "${fabricMcp.proxyCommand}";
        args = [];
        # Eager connection can prompt for a 1Password token on every retry.
        enabled = false;
        startupTimeoutMs = 30000;
        toolTimeoutMs = 120000;
      };
    }
    // lib.optionalAttrs enableBrowserMcpServers {
      chrome-devtools = {
        command = nodeNpx;
        args = sharedBrowserMcp.chromeDevtoolsMcpArgs;
        startupTimeoutMs = 30000;
        toolTimeoutMs = 120000;
      };
      chrome-beta-webmcp = {
        command = nodeNpx;
        args = sharedBrowserMcp.chromeBetaWebmcpMcpArgs;
        startupTimeoutMs = 30000;
        toolTimeoutMs = 120000;
      };
      playwright = {
        command = nodeNpx;
        args = [
          "-y"
          "@playwright/mcp@latest"
          "--browser"
          "chromium"
          "--executable-path"
          "${pkgs.google-chrome-beta}/bin/google-chrome-beta"
          "--user-data-dir"
          playwrightProfileDir
          "--output-dir"
          playwrightOutputDir
          "--viewport-size"
          "1440x900"
        ];
        env = {
          PLAYWRIGHT_SKIP_CHROMIUM_DOWNLOAD = "true";
          PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
        };
        startupTimeoutMs = 60000;
        toolTimeoutMs = 120000;
      };
    }
    // {
      # Read-only prediction market prices (Kalshi/Polymarket/PredictIt).
      # Nix-packaged stdio server — no API keys, no npx wrapper.
      kalshi = {
        command = "${predictionMarketsMcp}/bin/prediction-markets";
        args = [];
        startupTimeoutMs = 30000;
      };
    };

  kimiMcpConfig = pkgs.writeText "kimi-mcp.json" (
    builtins.toJSON { inherit mcpServers; } + "\n"
  );

  enableMcpConfig = mcpServers != {};
in
{
  # Install shared skills into ~/.agents/skills/ (kimi user-level scan dir).
  home.file = sharedSkillHomeFiles;

  home.activation.setupKimiMcpRuntimeDirs = lib.mkIf enableBrowserMcpServers (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    set -euo pipefail

    for dir in \
      "${playwrightProfileDir}" \
      "${playwrightOutputDir}"
    do
      ${pkgs.coreutils}/bin/mkdir -p "$dir"
      ${pkgs.coreutils}/bin/chmod 700 "$dir"
    done
  '');

  home.activation.materializeKimiMcpConfig = lib.mkIf enableMcpConfig (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    set -euo pipefail

    CONFIG="$HOME/.kimi-code/mcp.json"
    SRC="${kimiMcpConfig}"
    TEMP="$(${pkgs.coreutils}/bin/mktemp)"

    ${pkgs.coreutils}/bin/mkdir -p "$HOME/.kimi-code"

    if [ -L "$CONFIG" ]; then
      ${pkgs.coreutils}/bin/rm -f "$CONFIG"
    fi

    if [ -s "$CONFIG" ]; then
      # Keep servers the user added via /mcp-config, but replace each
      # Nix-managed entry wholesale so stale keys (e.g. a previously
      # hand-added `headers` pair or proxy `command`) cannot survive.
      # Carry forward an explicit Fabric on/off choice.
      if ! ${pkgs.jq}/bin/jq -s '
        .[0] as $cur | .[1] as $new
        | ($cur * $new)
        | .mcpServers = (($cur.mcpServers // {}) + $new.mcpServers)
        | if $new.mcpServers.fabric and ($cur.mcpServers.fabric.enabled | type) == "boolean"
          then .mcpServers.fabric.enabled = $cur.mcpServers.fabric.enabled
          else . end
      ' "$CONFIG" "$SRC" > "$TEMP"; then
        ${pkgs.coreutils}/bin/cp "$SRC" "$TEMP"
      fi
    else
      ${pkgs.coreutils}/bin/cp "$SRC" "$TEMP"
    fi

    ${pkgs.coreutils}/bin/install -m 0644 "$TEMP" "$CONFIG"
    ${pkgs.coreutils}/bin/rm -f "$TEMP"
  '');
}
