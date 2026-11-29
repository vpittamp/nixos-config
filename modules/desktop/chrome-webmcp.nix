# Chrome policy for Google's official WebMCP developer extensions
# Force-installs both extensions recommended by Google's WebMCP documentation:
#   https://developer.chrome.com/docs/ai/webmcp
#
# 1. "Model Context Tool Inspector" (Chrome Web Store, GoogleChromeLabs/webmcp-tools)
#    https://chromewebstore.google.com/detail/model-context-tool-inspec/gbpdfapgefenggkahomfgkhfehlcenpd
#    Inspects imperative/declarative WebMCP tools (`document.modelContext`), runs
#    tools manually with JSON args, and tests agentic Gemini tool calling (API key).
#
# 2. "WebMCP Extension" (GoogleChromeLabs/webmcp-extension, Example Agentic Extension)
#    https://github.com/GoogleChromeLabs/webmcp-extension
#    Demonstrates annotation-aware agentic execution (`readOnlyHint`,
#    `consequentialHint`, `untrustedContentHint`) using either Chrome's on-device
#    Prompt API (`#prompt-api-tool-use`) or the optional local `webmcp-extension-server`.
#    Built as a deterministically signed CRX3 + local `file://` update manifest XML
#    because branded Google Chrome (137+) ignores `--load-extension`.
#
# Contributed via services.onepassword.chromeManagedExtensions so all managed
# Chrome extensions merge into a single ExtensionSettings policy dictionary.
{ lib, pkgs, ... }:

let
  webmcpInspectorExtensionId = "gbpdfapgefenggkahomfgkhfehlcenpd";
  webmcpAgentExtension = pkgs.callPackage ../../packages/webmcp-extension.nix { };
in
{
  services.onepassword.chromeManagedExtensions = {
    ${webmcpInspectorExtensionId} = {
      installation_mode = "force_installed";
      update_url = "https://clients2.google.com/service/update2/crx";
      toolbar_pin = "force_pinned";
    };

    ${webmcpAgentExtension.extensionId} = {
      installation_mode = "force_installed";
      update_url = "file://${webmcpAgentExtension}/share/webmcp-extension-update.xml";
      toolbar_pin = "force_pinned";
    };
  };
}
