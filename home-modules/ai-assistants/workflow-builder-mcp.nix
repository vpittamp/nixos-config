{ config, lib, pkgs, ... }:

with lib;

let
  cfg = config.modules.aiAssistants.workflowBuilderMcp;
  proxyCommand = pkgs.writeShellScript "workflow-builder-mcp-proxy" ''
    set -euo pipefail

    api_key="''${WFB_API_KEY:-}"
    api_key_ref="''${WFB_API_KEY_OP_REF:-${cfg.apiKeyReference}}"
    op_bin="/run/wrappers/bin/op"
    if [ ! -x "$op_bin" ]; then
      op_bin="${pkgs._1password-cli}/bin/op"
    fi
    if [ -z "$api_key" ] && [ -n "$api_key_ref" ]; then
      sa_token="''${OP_SERVICE_ACCOUNT_TOKEN:-}"
      sa_token_file="''${OP_SERVICE_ACCOUNT_TOKEN_FILE:-/var/lib/onepassword/service-account-token}"
      if [ -z "$sa_token" ] && [ -r "$sa_token_file" ]; then
        sa_token="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$sa_token_file")"
      fi
      if [ -n "$sa_token" ]; then
        if ! api_key="$(${pkgs.coreutils}/bin/env -u OP_BIOMETRIC_UNLOCK_ENABLED OP_SERVICE_ACCOUNT_TOKEN="$sa_token" "$op_bin" read --no-newline "$api_key_ref" 2>/dev/null)"; then
          api_key=""
          case "$api_key_ref" in
            op://CLI/*|op://hub-eso/*) ;;
            *) api_key="$("$op_bin" read --no-newline "$api_key_ref" 2>/dev/null || true)" ;;
          esac
        fi
      else
        api_key="$("$op_bin" read --no-newline "$api_key_ref" 2>/dev/null || true)"
      fi
      unset sa_token sa_token_file
    fi
    if [ -z "$api_key" ]; then
      echo "WFB_API_KEY is required for workflow-builder MCP access." >&2
      echo "Create a workspace API key in Workflow Builder and store it at $api_key_ref, or set WFB_API_KEY explicitly." >&2
      exit 64
    fi

    # Codex explicitly forwards the available 1Password authentication path
    # and desktop IPC variables to this launcher so `op read` can resolve the
    # narrower workspace key. Do not let that authority or the raw workspace
    # credential survive into Node/mcp-remote.
    unset DBUS_SESSION_BUS_ADDRESS DISPLAY OP_BIOMETRIC_UNLOCK_ENABLED
    unset OP_SERVICE_ACCOUNT_TOKEN WAYLAND_DISPLAY WFB_API_KEY XDG_RUNTIME_DIR

    mcp_url="''${WFB_MCP_URL:-${cfg.url}}"
    export WFB_MCP_AUTH_HEADER="Bearer $api_key"
    args=(
      -y
      mcp-remote
      "$mcp_url"
      --transport
      http-only
      --header
      'Authorization:''${WFB_MCP_AUTH_HEADER}'
    )

    # A Workflow Builder session is optional lineage for goal/trace tools.
    # It is never inferred from an AI client's transport or conversation id.
    if [ -n "''${WFB_MCP_SESSION_ID:-}" ]; then
      args+=(--header 'X-Wfb-Session-Id:''${WFB_MCP_SESSION_ID}')
    fi

    exec "${pkgs.nodejs}/bin/npx" "''${args[@]}"
  '';
in
{
  options.modules.aiAssistants.workflowBuilderMcp = {
    enable = mkEnableOption "workflow-builder platform MCP server for local AI CLIs";

    tailnetHost = mkOption {
      type = types.str;
      default = "workflow-builder-mcp-dev.tail286401.ts.net";
      description = "Tailnet hostname for the default workflow-builder platform MCP server.";
    };

    url = mkOption {
      type = types.str;
      default = "https://workflow-builder-mcp-dev.tail286401.ts.net/mcp";
      description = "MCP Streamable HTTP URL consumed by local AI CLIs.";
    };

    apiKeyReference = mkOption {
      type = types.str;
      default = "op://hub-eso/WORKFLOW-BUILDER-MCP-API-KEY/password";
      description = ''
        1Password secret reference read at MCP proxy startup when WFB_API_KEY is
        unset. The reference may be overridden with WFB_API_KEY_OP_REF; the
        resolved key is never written into the Nix store or generated config.
      '';
    };

    proxyCommand = mkOption {
      type = types.package;
      readOnly = true;
      description = ''
        Shared stdio-to-HTTP proxy that authenticates with WFB_API_KEY or the
        configured 1Password reference, and optionally attaches the explicit
        WFB_MCP_SESSION_ID lineage header.
      '';
    };
  };

  config.modules.aiAssistants.workflowBuilderMcp.proxyCommand = proxyCommand;
}
